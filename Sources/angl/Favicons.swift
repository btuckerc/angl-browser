import AppKit
import ImageIO
import UniformTypeIdentifiers

/// UI reads are memory-only. A visible row may warm the shared host cache from disk.
/// Only a loaded document asks for its icon over the network.
@MainActor
enum Favicons {
    // Match media (including dark mode), prefer Retina-sized bitmaps and avoid giant
    // touch icons when a regular icon is available. Try at most one fallback.
    static let candidates = #"""
        const links = document.querySelectorAll('link[rel~="icon" i],link[rel~="apple-touch-icon" i]');
        const scores = new Map();
        for (let i = 0; i < Math.min(links.length, 64); i++) {
            const link = links[i];
            if (!link.hasAttribute('href') || (link.media && !matchMedia(link.media).matches)) continue;
            const url = link.href;
            if (url.length > 4096 || !/^https?:/i.test(url)) continue;
            const sizes = [...link.sizes].map(Number.parseFloat).filter(Number.isFinite);
            const svg = link.type === 'image/svg+xml' || /\.svg($|[?#])/i.test(url);
            let score = svg ? 2 : sizes.some(n => n >= 32 && n <= 96) ? 0 :
                !sizes.length ? 1 : sizes.some(n => n >= 32) ? 3 : 4;
            if (/apple-touch-icon/i.test(link.rel)) score += 5;
            scores.set(url, Math.min(scores.get(url) ?? Infinity, score));
        }
        const fallback = location.origin + '/favicon.ico';
        if (!scores.has(fallback)) scores.set(fallback, 10);
        return [...scores.keys()].sort((a, b) => scores.get(a) - scores.get(b)).slice(0, 2);
        """#

    // Each cache targets at most 1 MiB of 32×32 RGBA bitmaps. Tabs only hold a URL.
    private static func cache() -> NSCache<NSString, NSImage> {
        let result = NSCache<NSString, NSImage>()
        result.countLimit = 256
        return result
    }
    private static let hosts = cache(), sources = cache()
    // Misses never displace a real bitmap. Retry failed icon URLs after a short cooldown.
    private static let absent = cache(), missing = NSImage(size: .zero)
    private static let retryAfter: NSCache<NSURL, NSDate> = {
        let cache = NSCache<NSURL, NSDate>()
        cache.countLimit = 256
        return cache
    }()
    private static let files = DispatchQueue(label: "angl.favicons", qos: .utility)
    private static var readers: [String: [@MainActor () -> Void]] = [:]
    private static var requests: [URL: Task<CGImage?, Never>] = [:]
    private(set) static var generation = 0

    static func host(_ url: URL?) -> String? {
        guard let url, url.scheme == "http" || url.scheme == "https",
              let host = url.host(), !host.isEmpty, !host.contains("/") else { return nil }
        return host.lowercased()
    }

    static func cached(_ source: URL) -> NSImage? {
        sources.object(forKey: source.absoluteString as NSString)
    }

    static func stored(for url: URL?) -> NSImage? {
        guard let key = host(url) else { return nil }
        return hosts.object(forKey: key as NSString)
    }

    static func warm(for url: URL?, onLoad: @escaping @MainActor () -> Void) {
        guard let key = host(url), hosts.object(forKey: key as NSString) == nil,
              absent.object(forKey: key as NSString) == nil else { return }
        readers[key, default: []].append(onLoad)
        guard readers[key]?.count == 1 else { return }
        let file = Browser.shared.paths.faviconsDir.appendingPathComponent(key + ".png")
        let epoch = generation
        files.async {
            let bitmap = readCachedIcon(file)
            DispatchQueue.main.async {
                guard epoch == generation, let callbacks = readers.removeValue(forKey: key) else { return }
                guard let bitmap else { absent.setObject(missing, forKey: key as NSString); return }
                hosts.setObject(icon(bitmap), forKey: key as NSString)
                for callback in callbacks { callback() }
            }
        }
    }

    // Our PNGs are already fitted to 32px. Decode once on the file queue.
    private nonisolated static func readCachedIcon(_ file: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...32).contains(w), (1...32).contains(h) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func remember(_ image: NSImage, for host: String) {
        guard hosts.object(forKey: host as NSString) !== image else { return }
        absent.removeObject(forKey: host as NSString)
        hosts.setObject(image, forKey: host as NSString)
        if let callbacks = readers.removeValue(forKey: host) { for callback in callbacks { callback() } }
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let directory = Browser.shared.paths.faviconsDir
        files.async {
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dest, bitmap, nil)
            guard CGImageDestinationFinalize(dest) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: directory.appendingPathComponent(host + ".png"), options: .atomic)
        }
    }

    static func cancelPending() {
        generation &+= 1
        for task in requests.values { task.cancel() }
        requests.removeAll()
        readers.removeAll()
    }

    static func clear() {
        cancelPending()
        absent.removeAllObjects()
        retryAfter.removeAllObjects()
        hosts.removeAllObjects()
        sources.removeAllObjects()
        let directory = Browser.shared.paths.faviconsDir
        // Ordered after all previously enqueued writes.
        files.async { try? FileManager.default.removeItem(at: directory) }
    }

    static func fetch(_ source: URL) async -> NSImage? {
        if let hit = cached(source) { return hit }
        if let retry = retryAfter.object(forKey: source as NSURL), retry.timeIntervalSinceNow > 0 { return nil }
        let task = requests[source] ?? Task.detached(priority: .utility) { await download(source) }
        requests[source] = task
        let bitmap = await task.value
        guard requests[source] == task else { return cached(source) }
        requests[source] = nil
        guard let bitmap else {
            retryAfter.setObject(NSDate(timeIntervalSinceNow: 60), forKey: source as NSURL)
            return nil
        }
        let image = icon(bitmap)
        sources.setObject(image, forKey: source.absoluteString as NSString)
        return image
    }

    private static func icon(_ bitmap: CGImage) -> NSImage {
        NSImage(cgImage: bitmap, size: NSSize(width: 16, height: 16))
    }

    private nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    private nonisolated static func download(_ source: URL) async -> CGImage? {
        let task = session.dataTask(with: source)
        let data: Data? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                task.delegate = IconTransfer(continuation)
                task.resume()
            }
        } onCancel: { task.cancel() }
        guard !Task.isCancelled, let data else { return nil }
        return thumbnail(data)
    }

    private nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        // ImageIO does not thumbnail SVG. Render the private AppKit image once into
        // a fixed-size bitmap on this worker, without retaining the vector document.
        if data.count <= 128 * 1024, data.prefix(1024).range(of: Data("<svg".utf8)) != nil,
           let vector = NSImage(data: data),
           let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            vector.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
            return rep.cgImage
        }
        guard let image = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // ICO files often put a 16px representation first. Pick the smallest Retina version.
        var best: (index: Int, score: Int)?
        for i in 0..<min(16, CGImageSourceGetCount(image)) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(image, i, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
                  (1...1024).contains(w), (1...1024).contains(h) else { continue }
            let edge = max(w, h)
            let score = edge >= 32 ? edge : 2048 - edge
            if score < (best?.score ?? Int.max) { best = (i, score) }
            if edge == 32 { break }
        }
        guard let best else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(image, best.index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 32,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

/// A per-task delegate on URLSession's serial delegate queue. Cap the decoded HTTP
/// body even for chunked responses without iterating over the payload byte by byte.
private final class IconTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit = 512 * 1024
    private var data = Data()
    private let reply: CheckedContinuation<Data?, Never>

    init(_ reply: CheckedContinuation<Data?, Never>) { self.reply = reply }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              response.expectedContentLength <= limit else { completionHandler(.cancel); return }
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard chunk.count <= limit - data.count else { dataTask.cancel(); return }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        reply.resume(returning: error == nil ? data : nil)
    }
}
