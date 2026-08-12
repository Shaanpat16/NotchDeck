import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ShelfPane: View {
    @ObservedObject var shelf: ShelfService
    @ObservedObject var convert: ImageConvertService
    let isTargeted: Bool
    /// Last thing the drag machinery said. Only shown when a drag has happened.
    var dragStage: String? = nil

    var body: some View {
        VStack(spacing: 8) {
            if shelf.items.isEmpty {
                emptyState
            } else {
                strip
                footer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { shelf.prune() }
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: isTargeted ? "tray.and.arrow.down.fill" : "tray")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.white.opacity(0.35))

            Text(isTargeted ? "Drop to park them here" : "Shelf is empty")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))

            Text("Drag files onto the notch, or run  open -a NotchDeck <file>")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white.opacity(0.35))

            if let dragStage {
                Text("drag: \(dragStage)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.orange.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.accentColor.opacity(0.8) : Color.white.opacity(0.12),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                )
        )
    }

    // MARK: - Items

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(shelf.items) { item in
                    ShelfChip(item: item,
                              convert: convert,
                              onOpen: { shelf.open(item) },
                              onReveal: { shelf.reveal(item) },
                              onRemove: { shelf.remove(item) },
                              onAirDrop: { AirDrop.send([item.url]) })
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let dragStage {
                Text("drag: \(dragStage)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.orange.opacity(0.8))
                    .lineLimit(1)
            } else if let status = convert.status {
                Text(status)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            } else {
                Text(shelf.items.count == 1 ? "1 item" : "\(shelf.items.count) items")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.4))
            }

            Spacer()

            if AirDrop.isAvailable && !shelf.items.isEmpty {
                Button {
                    AirDrop.send(shelf.items.map(\.url))
                } label: {
                    Text("AirDrop all")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }

            Button {
                shelf.clear()
            } label: {
                Text("Clear")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Chip

private struct ShelfChip: View {
    let item: ShelfService.Item
    @ObservedObject var convert: ImageConvertService
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onRemove: () -> Void
    let onAirDrop: () -> Void

    @State private var hovering = false

    var body: some View {
        VStack(spacing: 5) {
            Image(nsImage: item.icon)
                .resizable()
                .frame(width: 38, height: 38)

            Text(item.name)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)

            Text(item.sizeText)
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.35))
                .lineLimit(1)
        }
        .frame(width: 74)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.12 : 0.06))
        )
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.7))
                        .background(Circle().fill(Color.black.opacity(0.6)))
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: -4)
            }
        }
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { onOpen() }
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open", action: onOpen)
            Button("Show in Finder", action: onReveal)

            if AirDrop.isAvailable {
                Button("Send via AirDrop", action: onAirDrop)
            }

            // Conversions write a new file alongside the original and never
            // touch what you dropped in.
            if ImageConvertService.isImage(item.url) {
                Divider()
                Menu("Convert to") {
                    ForEach(ImageConvertService.Format.allCases) { format in
                        Button(format.title) {
                            convert.convert(item.url, to: format)
                        }
                    }
                }
                Menu("Resize") {
                    ForEach(ImageConvertService.Resize.allCases) { size in
                        Button(size.title) {
                            convert.convert(item.url, to: .png, resize: size)
                        }
                    }
                }
            }

            Divider()
            Button("Remove from Shelf", action: onRemove)
        }
        .help(item.url.path)
    }
}
