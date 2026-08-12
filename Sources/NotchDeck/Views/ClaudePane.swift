import SwiftUI
import AppKit

struct ClaudePane: View {
    @ObservedObject var claude: ClaudeService
    /// Switches to the Terminal tab and starts `claude` so you can `/login`.
    let onLoginInTerminal: () -> Void

    @State private var apiKeyDraft: String = ""
    @State private var showingSetup: Bool = false
    @FocusState private var inputFocused: Bool

    private var setupVisible: Bool { showingSetup || !claude.backend.isReady }

    var body: some View {
        VStack(spacing: 7) {
            header

            if claude.needsLogin { loginBanner }

            if setupVisible {
                setup
            } else {
                transcript
                quickActions
                inputRow
            }
        }
        .onAppear {
            claude.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { inputFocused = true }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text(claude.backend.label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))

            if claude.isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
            }

            Spacer(minLength: 8)

            if claude.isBusy {
                miniButton("Stop") { claude.cancel() }
            } else if !claude.turns.isEmpty && !setupVisible {
                miniButton("Copy") { claude.copyLastResponse() }
                miniButton("New") { claude.reset() }
            }

            Button {
                showingSetup.toggle()
            } label: {
                Image(systemName: setupVisible ? "chevron.left" : "gearshape")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(width: 20, height: 18)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .help(setupVisible ? "Back" : "Connection settings")
            .disabled(!claude.backend.isReady && !showingSetup)
        }
    }

    // MARK: - Login banner

    private var loginBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "person.badge.key")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text("The CLI isn't logged in")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Log in once in the Terminal tab, then type /login")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Spacer(minLength: 6)

            miniButton("Log in") {
                claude.clearLoginWarning()
                onLoginInTerminal()
            }
            miniButton("Use key") {
                claude.clearLoginWarning()
                showingSetup = true
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }

    // MARK: - Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    if claude.turns.isEmpty {
                        Text("Ask anything. Answers stay in the notch.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.35))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    ForEach(claude.turns) { turn in
                        TurnRow(turn: turn).id(turn.id)
                    }

                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: claude.turns.count) { _, _ in
                withAnimation(Motion.content) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    // MARK: - Quick actions

    private var quickActions: some View {
        HStack(spacing: 6) {
            chip("Explain clipboard") {
                claude.askAboutClipboard(instruction: "Explain this concisely.")
            }
            chip("Rewrite it") {
                claude.askAboutClipboard(instruction: "Rewrite this to be clearer and tighter. Return only the rewrite.")
            }
            chip("Fix this command") {
                claude.askAboutClipboard(instruction: "This shell command isn't working. Tell me what's wrong and give me the corrected command.")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Input

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField("Ask Claude…", text: $claude.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .focused($inputFocused)
                .onSubmit { claude.sendDraft() }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )

            Button(action: { claude.sendDraft() }) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(canSend ? Color.white : Color.white.opacity(0.25)))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
        }
    }

    private var canSend: Bool {
        !claude.isBusy && !claude.draft.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - Setup

    private var setup: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 9) {
                if let path = claude.resolvedCLIPath {
                    labelled("CLI found", path)
                } else {
                    Text("No Claude CLI found on your PATH.")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("npm install -g @anthropic-ai/claude-code")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                }

                HStack(spacing: 8) {
                    miniButton("Test connection") { claude.runDiagnostics() }
                    miniButton("Log in via Terminal") { onLoginInTerminal() }
                    miniButton("Recheck") { claude.detectBackend() }
                }

                if let diagnostics = claude.diagnostics {
                    Text(diagnostics)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.05)))
                }

                Divider().overlay(Color.white.opacity(0.08))

                Text("Anthropic API key")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)

                HStack(spacing: 8) {
                    SecureField(claude.hasStoredKey ? "Key stored — paste to replace" : "sk-ant-…",
                                text: $apiKeyDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        )

                    miniButton("Save") {
                        claude.saveAPIKey(apiKeyDraft)
                        apiKeyDraft = ""
                    }

                    if claude.hasStoredKey {
                        miniButton("Remove") { claude.clearAPIKey() }
                    }
                }

                Toggle(isOn: Binding(
                    get: { claude.preferAPIKey },
                    set: { claude.preferAPIKey = $0 }
                )) {
                    Text("Use the API key even when the CLI is available")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .toggleStyle(.checkbox)

                Text("Keys live in your login Keychain, never on disk in the clear.")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.3))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func labelled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white.opacity(0.35))
                .kerning(0.5)
            Text(value)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.head)
        }
    }

    // MARK: - Bits

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .disabled(claude.isBusy)
    }

    private func miniButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.09)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Transcript row

private struct TurnRow: View {
    let turn: ClaudeService.Turn

    var body: some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(turn.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.accentColor.opacity(0.35))
                    )
                    .textSelection(.enabled)
            }

        case .assistant:
            HStack(alignment: .top, spacing: 0) {
                Text(turn.text.isEmpty ? "…" : turn.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.9))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 40)
            }

        case .system:
            Text(turn.text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.orange.opacity(0.85))
        }
    }
}
