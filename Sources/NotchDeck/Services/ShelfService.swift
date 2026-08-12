import AppKit
import Combine

/// File icons are surprisingly expensive to fetch and never change while the
/// app is running, so they're looked up once each.
enum IconCache {
    private static var cache: [String: NSImage] = [:]
    private static let lock = NSLock()

    static func icon(for url: URL) -> NSImage {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[url.path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[url.path] = image
        return image
    }
}

/// Files parked on the notch. Paths persist across launches; entries whose
/// file has since been moved or deleted are dropped on load.
final class ShelfService: ObservableObject {

    struct Item: Identifiable, Hashable {
        let id: String
        let url: URL

        init(url: URL) {
            self.url = url
            self.id = url.path
        }

        var name: String { url.lastPathComponent }

        /// Cached: `icon(forFile:)` hits the filesystem, and this is read on
        /// every redraw of every chip in the strip.
        var icon: NSImage {
            IconCache.icon(for: url)
        }

        var sizeText: String {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]) else {
                return ""
            }
            if let isDirectory = values.isDirectory, isDirectory { return "Folder" }
            guard let size = values.fileSize, size >= 0 else { return "" }
            return ByteFormat.size(UInt64(size))
        }
    }

    @Published private(set) var items: [Item] = []

    private let defaultsKey = "shelfPaths"
    private let maximumItems = 24

    init() {
        let saved = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        items = saved
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { Item(url: URL(fileURLWithPath: $0)) }
    }

    func add(_ urls: [URL]) {
        var next = items
        for url in urls where url.isFileURL {
            let item = Item(url: url)
            next.removeAll { $0.id == item.id }
            next.insert(item, at: 0)
        }
        if next.count > maximumItems { next = Array(next.prefix(maximumItems)) }
        items = next
        persist()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        persist()
    }

    func clear() {
        items = []
        persist()
    }

    func reveal(_ item: Item) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func open(_ item: Item) {
        NSWorkspace.shared.open(item.url)
    }

    /// Drop stale entries — useful after the user moves things around in Finder.
    func prune() {
        let alive = items.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        if alive.count != items.count {
            items = alive
            persist()
        }
    }

    private func persist() {
        UserDefaults.standard.set(items.map { $0.url.path }, forKey: defaultsKey)
    }
}
