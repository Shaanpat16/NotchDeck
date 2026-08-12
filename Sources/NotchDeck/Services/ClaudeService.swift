import AppKit
import Combine

/// Ask Claude without leaving what you're doing.
///
/// Two backends, tried in order:
///   1. The `claude` CLI, if it's on your machine — reuses the login you
///      already have, streams output as it arrives, no key to manage.
///   2. The Anthropic API with a key you paste once, stored in the Keychain.
final class ClaudeService: ObservableObject {

    // MARK: - Types

    enum Role { case user, assistant, system }

    struct Turn: Identifiable {
        let id = UUID()
        let role: Role
        var text: String
    }

    enum Backend: Equatable {
        case cli(path: String)
        case api
        case unavailable

        var label: String {
            switch self {
            case .cli: return "Claude CLI"
            case .api: return "Anthropic API"
            case .unavailable: return "Not set up"
            }
        }

        var isReady: Bool { self != .unavailable }
    }

    // MARK: - Published

    @Published private(set) var turns: [Turn] = []
    @Published private(set) var isBusy: Bool = false
    @Published private(set) var backend: Backend = .unavailable
    @Published var draft: String = ""

    /// Set when the CLI answers but says it has no credentials.
    @Published private(set) var needsLogin: Bool = false
    /// The CLI we resolved, shown in the UI so "which claude is it running?" is answerable.
    @Published private(set) var resolvedCLIPath: String?
    /// Raw output from the last connection test.
    @Published private(set) var diagnostics: String?

    /// Force a backend rather than preferring the CLI. Persisted.
    var preferAPIKey: Bool {
        get { UserDefaults.standard.bool(forKey: "claudePreferAPIKey") }
        set {
            UserDefaults.standard.set(newValue, forKey: "claudePreferAPIKey")
            detectBackend()
        }
    }

    private static let apiKeyAccount = "anthropic-api-key"
    private static let model = "claude-sonnet-5"

    private var currentProcess: Process?
    private var currentTask: URLSessionDataTask?

    // MARK: - Setup

    func start() {
        detectBackend()
    }

    func detectBackend() {
        let forceAPI = preferAPIKey
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = Self.findCLI()
            let hasKey = Keychain.get(account: Self.apiKeyAccount) != nil

            let resolved: Backend
            if forceAPI && hasKey {
                resolved = .api
            } else if let found {
                resolved = .cli(path: found)
            } else if hasKey {
                resolved = .api
            } else {
                resolved = .unavailable
            }

            DispatchQueue.main.async {
                self?.resolvedCLIPath = found
                self?.backend = resolved
            }
        }
    }

    /// Runs `claude --version` and a one-word prompt, and reports exactly what
    /// came back — so "it isn't working" turns into a message you can act on.
    func runDiagnostics() {
        guard case .cli(let path) = backend else {
            diagnostics = "No CLI resolved. Backend is \(backend.label)."
            return
        }
        diagnostics = "Testing \(path)…"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let version = Self.shellCapture("exec \(Self.quote(path)) --version")
            let ping = Self.shellCapture("exec \(Self.quote(path)) -p", stdin: "reply with the single word ok")

            let report = """
            path: \(path)
            --version: \(version.isEmpty ? "(no output)" : version)
            -p test: \(ping.isEmpty ? "(no output)" : ping)
            """
            DispatchQueue.main.async {
                self?.diagnostics = report
                if Self.looksLikeAuthFailure(ping) { self?.needsLogin = true }
            }
        }
    }

    /// The command to run in the Terminal tab to authenticate.
    static let loginCommand = "claude"

    private static func findCLI() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.local/bin/claude",
            "\(home)/.bun/bin/claude",
            "/usr/bin/claude"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }

        // Last resort: ask a login shell, which knows about nvm/asdf/etc.
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lc", "command -v claude"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do { try process.run() } catch { return nil }
        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let path = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Keychain.set(trimmed, account: Self.apiKeyAccount)
        detectBackend()
    }

    func clearAPIKey() {
        Keychain.delete(account: Self.apiKeyAccount)
        detectBackend()
    }

    var hasStoredKey: Bool { Keychain.get(account: Self.apiKeyAccount) != nil }

    // MARK: - Conversation

    func reset() {
        cancel()
        turns = []
    }

    func cancel() {
        currentProcess?.terminate()
        currentProcess = nil
        currentTask?.cancel()
        currentTask = nil
        isBusy = false
    }

    func sendDraft() {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        draft = ""
        send(prompt)
    }

    /// Ask about whatever is on the clipboard right now.
    func askAboutClipboard(instruction: String) {
        guard let clip = NSPasteboard.general.string(forType: .string),
              !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            turns.append(Turn(role: .system, text: "Clipboard is empty."))
            return
        }
        let clipped = clip.count > 6000 ? String(clip.prefix(6000)) + "\n…(truncated)" : clip
        send("\(instruction)\n\n---\n\(clipped)\n---", display: instruction + " (clipboard)")
    }

    func send(_ prompt: String, display: String? = nil) {
        guard !isBusy else { return }

        turns.append(Turn(role: .user, text: display ?? prompt))
        turns.append(Turn(role: .assistant, text: ""))
        isBusy = true

        switch backend {
        case .cli(let path):
            runCLI(path: path, prompt: prompt)
        case .api:
            runAPI(prompt: prompt)
        case .unavailable:
            finish(with: "No backend configured. Install the Claude CLI, or paste an Anthropic API key below.")
        }
    }

    // MARK: - CLI backend

    /// Single-quote a path for safe interpolation into a shell command.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Build the Process. Everything goes through a *login* shell rather than
    /// exec'ing the binary directly: an app launched from Finder inherits an
    /// almost-empty environment — no PATH beyond /usr/bin, no node version
    /// manager shims, none of the ANTHROPIC_* variables you may have set in
    /// your profile. The CLI needs all of that.
    private static func loginShellProcess(_ command: String) -> Process {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser

        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "dumb"
        environment["NO_COLOR"] = "1"
        process.environment = environment
        return process
    }

    /// Synchronous helper for diagnostics.
    private static func shellCapture(_ command: String, stdin: String? = nil) -> String {
        let process = loginShellProcess(command)
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output

        let input = Pipe()
        process.standardInput = input

        do { try process.run() } catch { return "launch failed: \(error.localizedDescription)" }

        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try? input.fileHandleForWriting.close()

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(data: data, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeAuthFailure(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("/login")
            || lower.contains("invalid api key")
            || lower.contains("not authenticated")
            || lower.contains("please run")
            || lower.contains("unauthorized")
    }

    private func runCLI(path: String, prompt: String) {
        // The prompt goes in on stdin, so no amount of quotes, backticks or
        // newlines in what you type can break the command line.
        let process = Self.loginShellProcess("exec \(Self.quote(path)) -p")

        let output = Pipe()
        let errors = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { self?.appendToAssistant(chunk) }
        }

        process.terminationHandler = { [weak self] finished in
            output.fileHandleForReading.readabilityHandler = nil
            let errorText = String(data: errors.fileHandleForReading.readDataToEndOfFile(),
                                   encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            DispatchQueue.main.async {
                guard let self else { return }
                self.currentProcess = nil
                self.isBusy = false
                self.trimAssistant()

                let combined = (self.turns.last?.text ?? "") + "\n" + errorText

                if Self.looksLikeAuthFailure(combined) {
                    self.needsLogin = true
                    self.replaceAssistant(with: "The Claude CLI isn't logged in yet.")
                    return
                }

                if finished.terminationStatus != 0, self.lastAssistantIsEmpty {
                    self.replaceAssistant(with: errorText.isEmpty
                                          ? "claude exited with status \(finished.terminationStatus)."
                                          : errorText)
                }
            }
        }

        do {
            try process.run()
            currentProcess = process
            input.fileHandleForWriting.write(Data(prompt.utf8))
            try? input.fileHandleForWriting.close()
        } catch {
            finish(with: "Could not launch the Claude CLI: \(error.localizedDescription)")
        }
    }

    func clearLoginWarning() {
        needsLogin = false
    }

    // MARK: - API backend

    private func runAPI(prompt: String) {
        guard let key = Keychain.get(account: Self.apiKeyAccount) else {
            finish(with: "No API key stored.")
            return
        }
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else {
            finish(with: "Bad endpoint.")
            return
        }

        // Send the recent transcript so follow-up questions have context.
        // `dropLast(2)` skips the user turn and empty assistant turn that
        // `send` just appended for this very request.
        let previous: [Turn] = Array(
            turns
                .dropLast(2)
                .filter { $0.role == .user || $0.role == .assistant }
                .suffix(8)
        )

        var messages: [[String: String]] = previous.map { turn in
            ["role": turn.role == .user ? "user" : "assistant", "content": turn.text]
        }
        messages.append(["role": "user", "content": prompt])

        let payload: [String: Any] = [
            "model": Self.model,
            "max_tokens": 1024,
            "messages": messages
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 120

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.currentTask = nil

                if let error {
                    self.finish(with: "Request failed: \(error.localizedDescription)")
                    return
                }
                guard let data,
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else {
                    self.finish(with: "Unreadable response.")
                    return
                }
                if let apiError = root["error"] as? [String: Any],
                   let message = apiError["message"] as? String {
                    self.finish(with: "API error: \(message)")
                    return
                }

                let blocks = root["content"] as? [[String: Any]] ?? []
                let text = blocks
                    .compactMap { $0["text"] as? String }
                    .joined()
                self.finish(with: text.isEmpty ? "(empty response)" : text)
            }
        }
        currentTask = task
        task.resume()
    }

    // MARK: - Transcript helpers

    private var lastAssistantIsEmpty: Bool {
        guard let last = turns.last, last.role == .assistant else { return false }
        return last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func appendToAssistant(_ chunk: String) {
        guard let index = turns.lastIndex(where: { $0.role == .assistant }) else { return }
        turns[index].text += chunk
    }

    private func replaceAssistant(with text: String) {
        guard let index = turns.lastIndex(where: { $0.role == .assistant }) else { return }
        turns[index].text = text
    }

    private func trimAssistant() {
        guard let index = turns.lastIndex(where: { $0.role == .assistant }) else { return }
        turns[index].text = turns[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func finish(with text: String) {
        replaceAssistant(with: text)
        isBusy = false
    }

    func copyLastResponse() {
        guard let last = turns.last(where: { $0.role == .assistant }), !last.text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(last.text, forType: .string)
    }
}
