import AppKit
import Darwin
import Combine

/// The last few things that landed in ~/Downloads.
///
/// The folder is where most files arrive and the worst place to find them
/// again. Stacks help, but only if the Dock is visible and only by opening a
/// fan you then have to aim at.
final class DownloadsService: ObservableObject {

    struct Entry: Identifiable, Equatable {
        let id: String
        let url: URL
        let added: Date
        let isDirectory: Bool

        var name: String { url.lastPathComponent }
        var icon: NSImage { IconCache.icon(for: url) }

        /// "2m", "3h", "yesterday"
        var age: String {
            let seconds = Int(Date().timeIntervalSince(added))
            if seconds < 60 { return "now" }
            if seconds < 3600 { return "\(seconds / 60)m" }
            if seconds < 86_400 { return "\(seconds / 3600)h" }
            let days = seconds / 86_400
            return days == 1 ? "yesterday" : "\(days)d"
        }
    }

    @Published private(set) var entries: [Entry] = []

    private let limit = 12
    private var timer: Timer?
    private var watcher: DispatchSourceFileSystemObject?
    private var descriptor: CInt = -1

    private var folder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    // MARK: - Lifecycle

    func start() {
        guard timer == nil else { return }
        refresh()
        startWatching()

        // The watcher catches most changes; this is a backstop for the cases it
        // misses, like a file being renamed in place after a download finishes.
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        watcher?.cancel()
        watcher = nil
        if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
        }
    }

    private func startWatching() {
        guard watcher == nil else { return }
        // `Darwin.` qualified: this type also has an `open(_ entry:)` method,
        // and the instance method wins name resolution otherwise.
        descriptor = Darwin.open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            // Downloads land as .crdownload/.part first and get renamed; a beat
            // of delay means we list the finished file rather than the stub.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.refresh() }
        }
        source.resume()
        watcher = source
    }

    // MARK: - Reading

    func refresh() {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .contentModificationDateKey,
                                      .isDirectoryKey, .isHiddenKey]

        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return }

        let mapped: [Entry] = contents.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            if values.isHidden == true { return nil }

            // Skip half-finished downloads.
            let ext = url.pathExtension.lowercased()
            if ["crdownload", "part", "download", "tmp"].contains(ext) { return nil }

            let added = values.addedToDirectoryDate ?? values.contentModificationDate ?? .distantPast
            return Entry(id: url.path,
                         url: url,
                         added: added,
                         isDirectory: values.isDirectory ?? false)
        }

        let sorted = Array(mapped.sorted { $0.added > $1.added }.prefix(limit))
        if entries != sorted { entries = sorted }
    }

    // MARK: - Actions

    func open(_ entry: Entry) {
        NSWorkspace.shared.open(entry.url)
    }

    func reveal(_ entry: Entry) {
        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
    }

    func openFolder() {
        NSWorkspace.shared.open(folder)
    }
}
