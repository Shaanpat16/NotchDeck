import SwiftUI
import AppKit
import SwiftTerm

struct TerminalPane: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        VStack(spacing: 6) {
            header
            TerminalHost(session: session)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
                )
        }
        .onAppear { session.startIfNeeded() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))

            Text(session.shortDirectory)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .truncationMode(.head)

            if !session.isRunning {
                Text(session.lastExitCode.map { "exited (\($0))" } ?? "stopped")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.orange.opacity(0.9))
            }

            Spacer(minLength: 8)

            headerButton("arrow.clockwise", help: "Restart shell") { session.restart() }
            headerButton("eraser", help: "Clear") { session.clear() }
            headerButton("arrow.up.forward.app", help: "Open in Terminal.app") {
                session.openInTerminalApp()
            }
        }
    }

    private func headerButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 20, height: 18)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Bridges the long-lived `LocalProcessTerminalView` into SwiftUI. The view is
/// owned by `TerminalSession`, so this wrapper deliberately just hands the same
/// instance back every time rather than making a new one.
private struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        session.startIfNeeded()
        return session.view
    }

    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {
        // Give the terminal keyboard focus whenever the tab is on screen.
        if let window = nsView.window, window.firstResponder !== nsView {
            DispatchQueue.main.async {
                window.makeFirstResponder(nsView)
            }
        }
    }
}
