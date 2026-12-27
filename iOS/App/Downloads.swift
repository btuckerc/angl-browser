import UIKit
import WebKit

/// A download is written only after confirmation, into a new app-owned
/// directory. A Files export is always an explicit user action.
@MainActor
final class Downloads: NSObject, WKDownloadDelegate, UIDocumentPickerDelegate {
    weak var browser: BrowserViewController?
    private let root = FileManager.default.temporaryDirectory.appending(path: "angl-downloads", directoryHint: .isDirectory)
    private var transfer: WKDownload?
    private var space: BrowserSpace?
    private weak var initiator: BrowserPage?
    private weak var exportPicker: UIDocumentPickerViewController?
    private var file: URL?
    private var ready = false

    init(browser: BrowserViewController) {
        self.browser = browser
        super.init()
        // Leftover temporary exports after an interrupted launch are never a library.
        try? FileManager.default.removeItem(at: root)
    }

    func adopt(_ download: WKDownload, from page: BrowserPage) {
        guard let browser, browser.currentPage === page, browser.canPresent,
              transfer == nil, file == nil else {
            download.cancel { _ in }
            page.releaseDownloadPlaceholder()
            if browser?.currentPage === page {
                browser?.notify("Another download is in progress", "Finish or cancel it from the browser menu in the Space where it started.")
            }
            return
        }
        transfer = download
        initiator = page
        space = page.space
        download.delegate = self
    }

    static func filename(_ suggested: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}")
            .union(.controlCharacters).union(.newlines)
        let cleaned = suggested.components(separatedBy: banned).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var result = ""
        for ch in cleaned {
            if result.utf8.count + ch.utf8.count > 200 { break }
            result.append(ch)
        }
        return result.isEmpty ? "Download" : result
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        guard let browser, transfer === download, browser.canPresent, browser.model.space === space,
              let initiator, browser.currentPage === initiator else {
            if transfer === download { initiator?.releaseDownloadPlaceholder(); clear() }
            return nil
        }
        let name = Self.filename(suggestedFilename)
        let source = response.url?.displayHost ?? ""
        let size = response.expectedContentLength > 0
            ? ByteCountFormatter.string(fromByteCount: response.expectedContentLength, countStyle: .file) : ""
        let detail = [source, size].filter { !$0.isEmpty }.joined(separator: " · ")
        let approved = await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: "Download “\(name)”?", message: detail, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "Download", style: .default) { _ in continuation.resume(returning: true) })
            browser.present(alert, animated: true)
        }
        guard transfer === download else { return nil }
        initiator.releaseDownloadPlaceholder()
        guard browser.model.space === space, browser.currentPage === initiator else { clear(); return nil }
        if initiator.canResetToStart { browser.resetCurrent() }
        guard approved else { clear(); return nil }
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            file = folder.appending(component: name)
            return file
        } catch {
            clear()
            browser.notify("Couldn’t start download", error.localizedDescription)
            return nil
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard transfer === download else { return }
        transfer = nil
        ready = true
        export()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard transfer === download else { return }
        let showError = browser?.model.space === space
        clear()
        if showError, (error as? URLError)?.code != .cancelled {
            browser?.notify("Download failed", error.localizedDescription)
        }
    }

    func discard(in space: BrowserSpace) {
        guard self.space === space else { return }
        clear()
    }

    var menu: UIMenu? {
        guard let space, browser?.model.space === space, let file else { return nil }
        var items: [UIAction] = []
        if ready {
            items.append(UIAction("Save to Files", "square.and.arrow.down") { [weak self] in
                guard let self, self.file == file, browser?.model.space === space else { return }
                export()
            })
        }
        let bytes = transfer.map { ByteCountFormatter.string(fromByteCount: $0.progress.completedUnitCount, countStyle: .file) }
        let title = bytes.map { "Cancel Download (\($0))" } ?? "Discard Download"
        items.append(UIAction(title, "xmark.circle", destructive: true) { [weak self] in
            guard let self, self.file == file, browser?.model.space === space else { return }
            clear()
        })
        return UIMenu(title: file.lastPathComponent, options: .displayInline, children: items)
    }

    private func export() {
        guard let file, ready, let browser, browser.canPresent, let space,
              space === browser.model.space else { return }
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        exportPicker = picker
        picker.delegate = self
        browser.present(picker, animated: true)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if exportPicker === controller { clear() }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if exportPicker === controller { clear() }
    }

    private func clear() {
        let previous = transfer
        exportPicker?.delegate = nil
        exportPicker = nil
        transfer = nil
        initiator = nil
        previous?.delegate = nil
        previous?.cancel { _ in }
        if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        file = nil
        space = nil
        ready = false
    }
}

extension BrowserViewController {
    func adopt(_ download: WKDownload, from page: BrowserPage) {
        downloads.adopt(download, from: page)
    }
}
