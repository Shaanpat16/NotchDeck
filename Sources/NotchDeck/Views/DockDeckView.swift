import SwiftUI
import AppKit

/// The split strip: a row of tabs down one side, contents along the rest.
struct DockDeckView: View {
    @ObservedObject var controller: DockDeckController
    @ObservedObject var state: NotchState
    @ObservedObject var downloads: DownloadsService
    @ObservedObject var shelf: ShelfService
    @ObservedObject var clipboard: ClipboardService

    init(controller: DockDeckController, state: NotchState) {
        self.controller = controller
        self.state = state
        self.downloads = state.downloads
        self.shelf = state.shelf
        self.clipboard = state.clipboard
    }

    var body: some View {
        HStack(spacing: 0) {
            rail
            Divider().overlay(Color.primary.opacity(0.08))
            content
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(state.isDropTargeted
                                ? Color.accentColor.opacity(0.9)
                                : Color.primary.opacity(0.10),
                                lineWidth: state.isDropTargeted ? 2 : 1)
                )
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        )
        .animation(Motion.hover, value: state.isDropTargeted)
    }

    // MARK: - Rail

    private var rail: some View {
        VStack(spacing: 4) {
            ForEach(DockDeckController.Section.allCases) { item in
                Button {
                    controller.section = item
                } label: {
                    Image(systemName: item.symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(controller.section == item ? .primary : .tertiary)
                        .frame(width: 26, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(controller.section == item
                                      ? Color.primary.opacity(0.10)
                                      : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.title)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch controller.section {
        case .downloads: downloadsStrip
        case .shelf: shelfStrip
        case .clips: clipsStrip
        }
    }

    private var downloadsStrip: some View {
        Group {
            if downloads.entries.isEmpty {
                empty("Nothing downloaded lately", symbol: "arrow.down.circle")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(downloads.entries) { entry in
                            FileTile(icon: entry.icon,
                                     name: entry.name,
                                     detail: entry.age,
                                     url: entry.url,
                                     onOpen: { downloads.open(entry) },
                                     onReveal: { downloads.reveal(entry) },
                                     onShelve: { state.accept(urls: [entry.url]) })
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
    }

    private var shelfStrip: some View {
        Group {
            if shelf.items.isEmpty {
                empty("Drop files here", symbol: "tray")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shelf.items) { item in
                            FileTile(icon: item.icon,
                                     name: item.name,
                                     detail: item.sizeText,
                                     url: item.url,
                                     onOpen: { shelf.open(item) },
                                     onReveal: { shelf.reveal(item) },
                                     onShelve: nil,
                                     onRemove: { shelf.remove(item) })
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
    }

    private var clipsStrip: some View {
        Group {
            if clipboard.entries.isEmpty {
                empty("Nothing copied yet", symbol: "doc.on.clipboard")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(clipboard.filtered.prefix(12)) { entry in
                            Button {
                                clipboard.copy(entry)
                            } label: {
                                Text(entry.preview)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.primary)
                                    .lineLimit(3)
                                    .multilineTextAlignment(.leading)
                                    .frame(width: 118, height: 58, alignment: .topLeading)
                                    .padding(8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.primary.opacity(0.06))
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("Click to copy")
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
    }

    private func empty(_ text: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .light))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Tile

private struct FileTile: View {
    let icon: NSImage
    let name: String
    let detail: String
    let url: URL
    let onOpen: () -> Void
    let onReveal: () -> Void
    var onShelve: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil

    @State private var hovering = false

    var body: some View {
        VStack(spacing: 3) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 30, height: 30)

            Text(name)
                .font(.system(size: 9, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)

            Text(detail)
                .font(.system(size: 8))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(width: 68)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.10 : 0.04))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onOpen)
        // Dragging out of the deck gives you the real file, so this works as a
        // staging area rather than just a list.
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open", action: onOpen)
            Button("Show in Finder", action: onReveal)
            if let onShelve {
                Button("Add to Shelf", action: onShelve)
            }
            if AirDrop.isAvailable {
                Button("Send via AirDrop") { AirDrop.send([url]) }
            }
            if let onRemove {
                Divider()
                Button("Remove", action: onRemove)
            }
        }
        .help(url.path)
    }
}
