import SwiftUI
import AppKit

struct ClipboardPane: View {
    @ObservedObject var clipboard: ClipboardService
    @ObservedObject var biometrics: BiometricService
    @ObservedObject var prefs: Preferences

    @FocusState private var searchFocused: Bool
    @State private var justCopied: UUID?

    private var results: [ClipboardService.Entry] { clipboard.filtered }

    /// Clipboard history is a log of everything you've copied. If it's locked,
    /// it stays locked until you prove it's you.
    private var locked: Bool {
        prefs.lockClipboard && biometrics.available && !biometrics.isUnlocked
    }

    var body: some View {
        VStack(spacing: 7) {
            if locked {
                lockScreen
            } else {
                searchRow

                if results.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
        }
        .onAppear {
            clipboard.start()
            biometrics.refreshAvailability()
            guard !locked else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { searchFocused = true }
        }
    }

    // MARK: - Locked

    private var lockScreen: some View {
        VStack(spacing: 10) {
            Image(systemName: "touchid")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Color.accentColor)

            Text("Clipboard locked")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)

            Text("Unlock with \(biometrics.methodLabel) to see what you've copied")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)

            Button {
                biometrics.unlock(reason: "unlock your clipboard history") { unlocked in
                    if unlocked { focusSearchSoon() }
                }
            } label: {
                Text(biometrics.methodLabel == "Touch ID" ? "Touch ID" : "Unlock")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)

            if let error = biometrics.lastError {
                Text(error)
                    .font(.system(size: 9))
                    .foregroundStyle(.orange.opacity(0.85))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func focusSearchSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { searchFocused = true }
    }

    // MARK: - Search

    private var searchRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))

                TextField("Search clipboard…", text: $clipboard.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .focused($searchFocused)
                    .onSubmit {
                        // Enter copies the top result — the fast path.
                        if let first = results.first { copy(first) }
                    }

                if !clipboard.query.isEmpty {
                    Button { clipboard.query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            )

            Text("\(clipboard.entries.count)")
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(.white.opacity(0.35))
                .monospacedDigit()

            Button { clipboard.clearUnpinned() } label: {
                Text("Clear")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .help("Clear everything except pinned items")
        }
    }

    // MARK: - List

    private var list: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 4) {
                ForEach(results) { entry in
                    ClipRow(entry: entry,
                            copied: justCopied == entry.id,
                            onCopy: { copy(entry) },
                            onPin: { clipboard.togglePin(entry) },
                            onDelete: { clipboard.remove(entry) })
                }
            }
            .padding(.vertical, 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: clipboard.query.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.white.opacity(0.3))
            Text(clipboard.query.isEmpty ? "Nothing copied yet" : "No matches")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
            if clipboard.query.isEmpty {
                Text("Copy anything and it shows up here")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func copy(_ entry: ClipboardService.Entry) {
        clipboard.copy(entry)
        justCopied = entry.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            if justCopied == entry.id { justCopied = nil }
        }
    }
}

// MARK: - Row

private struct ClipRow: View {
    let entry: ClipboardService.Entry
    let copied: Bool
    let onCopy: () -> Void
    let onPin: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            icon

            VStack(alignment: .leading, spacing: 1) {
                Text(copied ? "Copied" : entry.preview)
                    .font(.system(size: 11, design: entry.isImage ? .default : .monospaced))
                    .foregroundStyle(copied ? Color.green : .white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 6) {
                    if let source = entry.sourceApp {
                        Text(source)
                    }
                    Text(Self.relative(entry.date))
                    if entry.lineCount > 1 && !entry.isImage {
                        Text("\(entry.lineCount) lines")
                    }
                }
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.3))
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if hovering || entry.pinned {
                Button(action: onPin) {
                    Image(systemName: entry.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(entry.pinned ? Color.accentColor : .white.opacity(0.4))
                        .frame(width: 18, height: 16)
                }
                .buttonStyle(.plain)
                .help(entry.pinned ? "Unpin" : "Pin")
            }

            if hovering {
                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white.opacity(0.4))
                        .frame(width: 18, height: 16)
                }
                .buttonStyle(.plain)
                .help("Remove")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.10 : 0.05))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onCopy)
    }

    @ViewBuilder
    private var icon: some View {
        if let data = entry.imageData, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 22, height: 18)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
                .frame(width: 22)
        }
    }

    /// A small nicety: show what kind of thing it is at a glance.
    private var symbol: String {
        let text = entry.text ?? ""
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return "link" }
        if text.hasPrefix("/") || text.hasPrefix("~/") { return "folder" }
        if text.contains("@") && text.contains(".") && !text.contains(" ") { return "envelope" }
        if entry.lineCount > 3 { return "text.alignleft" }
        return "textformat"
    }

    private static func relative(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86_400 { return "\(seconds / 3600)h ago" }
        return "\(seconds / 86_400)d ago"
    }
}
