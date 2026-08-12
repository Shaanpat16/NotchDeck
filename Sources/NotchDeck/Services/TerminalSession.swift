import AppKit
import Combine
import SwiftTerm

/// A real pseudo-terminal running your login shell, hosted inside the notch.
///
/// The `LocalProcessTerminalView` is owned here rather than by the SwiftUI
/// wrapper so the shell survives tab switches and collapse/expand cycles —
/// you keep your history and your working directory.
final class TerminalSession: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {

    @Published private(set) var title: String = "shell"
    @Published private(set) var directory: String = ""
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var lastExitCode: Int32?

    let view: LocalProcessTerminalView

    override init() {
        view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 220))
        super.init()
        view.processDelegate = self
        applyAppearance()
    }

    // MARK: - Appearance
    //
    // If SwiftTerm's API ever drifts, these three lines are the first thing to
    // delete — everything else here uses long-stable API.
    private func applyAppearance() {
        view.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = NSColor(white: 0.92, alpha: 1.0)
    }

    // MARK: - Process

    func startIfNeeded() {
        guard !isRunning else { return }
        isRunning = true
        lastExitCode = nil

        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let shellName = (shell as NSString).lastPathComponent
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        directory = home
        title = shellName

        // A leading dash in argv[0] is how you ask for a login shell, which is
        // what makes ~/.zprofile and your PATH show up.
        view.startProcess(executable: shell,
                          args: [],
                          environment: nil,
                          execName: "-\(shellName)",
                          currentDirectory: home)
    }

    func restart() {
        if isRunning { view.terminate() }
        isRunning = false
        startIfNeeded()
    }

    func terminate() {
        guard isRunning else { return }
        view.terminate()
        isRunning = false
    }

    /// Feed text to the shell as if it had been typed.
    func send(_ text: String) {
        let bytes = Array(text.utf8)
        view.process.send(data: bytes[...])
    }

    func run(_ command: String) {
        send(command + "\n")
    }

    func clear() {
        // Ctrl-L, same as the shell's own clear binding.
        send("\u{0C}")
    }

    /// Hand the current directory off to Terminal.app for real work.
    func openInTerminalApp() {
        let path = directory.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.path
            : directory
        let source = """
        tell application "Terminal"
            activate
            do script "cd \(path.replacingOccurrences(of: "\"", with: "\\\""))"
        end tell
        """
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
        }
    }

    var shortDirectory: String {
        guard !directory.isEmpty else { return "~" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if directory == home { return "~" }
        if directory.hasPrefix(home) {
            return "~" + directory.dropFirst(home.count)
        }
        return directory
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        // The view handles the ioctl itself; nothing needed here.
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard !title.isEmpty else { return }
        DispatchQueue.main.async { self.title = title }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory else { return }
        // OSC 7 arrives as a file:// URL.
        let path = URL(string: directory)?.path ?? directory
        DispatchQueue.main.async { self.directory = path }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async {
            self.isRunning = false
            self.lastExitCode = exitCode
        }
    }
}
