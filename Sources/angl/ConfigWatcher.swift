import Foundation

/// Watches config directories, and the files in them for editors that write in place rather than
/// replacing the file, and calls back on the main thread, debounced.
@MainActor
final class ConfigWatcher {
    private var sources: [DispatchSourceFileSystemObject] = []
    private var files: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    private let dirs: [URL]
    private let onChange: @MainActor () -> Void

    init(dirs: [URL], onChange: @escaping @MainActor () -> Void) {
        self.dirs = dirs
        self.onChange = onChange
        sources = dirs.compactMap(watch)
        watchFiles()
    }

    private func watch(_ url: URL) -> DispatchSourceFileSystemObject? {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend],
                                                          queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.schedule() } }
        s.setCancelHandler { close(fd) }
        s.resume()
        return s
    }

    /// Again after every change: a replaced file is another file.
    private func watchFiles() {
        files.forEach { $0.cancel() }
        files = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { ["settings.json", "theme.json", "keys.json"].contains($0.lastPathComponent) || $0.pathExtension == "css" }
            .compactMap(watch)
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.watchFiles()
                self?.onChange()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    deinit { (sources + files).forEach { $0.cancel() } }
}
