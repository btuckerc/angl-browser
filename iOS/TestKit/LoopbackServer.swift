import Foundation
import Network
import os

/// In-process HTTP fixtures for XCTest and XCUI. No port reservation, public
/// site, preexisting login, resource in the production app, or LAN listener.
final class LoopbackServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "angl.tests.http")
    private let offline = OSAllocatedUnfairLock(initialState: false)

    func setOffline(_ value: Bool) {
        offline.withLock { $0 = value }
    }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [queue, offline] connection in
            connection.start(queue: queue)
            if offline.withLock({ $0 }) { connection.cancel(); return }
            Self.receive(connection, Data())
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    guard let port = listener.port,
                          let base = URL(string: "http://127.0.0.1:\(port.rawValue)/") else {
                        return continuation.resume(throwing: URLError(.badURL))
                    }
                    continuation.resume(returning: base)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private static func receive(_ connection: NWConnection, _ previous: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { part, _, complete, error in
            guard error == nil, let part, previous.count + part.count <= 32_768 else {
                connection.cancel()
                return
            }
            let bytes = previous + part
            guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if complete { connection.cancel() } else { receive(connection, bytes) }
                return
            }
            let request = String(decoding: bytes, as: UTF8.self)
            let path = request.split(separator: " ").dropFirst().first?.split(separator: "?").first ?? "/"
            if path == "/aborted" {
                connection.cancel()
                return
            }
            let (type, text) = response(path)
            let body = Data(text.utf8)
            let header = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n" +
                "Connection: close\r\nCache-Control: no-store\r\n\r\n"
            let payload = Data(header.utf8) + body
            let send: @Sendable () -> Void = {
                connection.send(content: payload, completion: .contentProcessed { _ in connection.cancel() })
            }
            if path == "/hold" { DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: send) }
            else if path == "/delayed" { DispatchQueue.global().asyncAfter(deadline: .now() + 1.2, execute: send) }
            else { send() }
        }
    }

    private static func response(_ path: Substring) -> (String, String) {
        let html = "text/html; charset=utf-8"
        if path == "/sample.txt" {
            return ("text/plain\r\nContent-Disposition: attachment; filename=angl-sample.txt", "angl test download\n")
        }
        if path == "/pixel.js" { return ("text/javascript", "document.title = 'Script loaded'") }
        if path == "/perf" { return (html, workload) }
        if path == "/waiting" {
            return (html, "<title>Catalog</title><img src='/hold' alt='Loading'>")
        }
        if path == "/catalog" {
            return (html, "<title>Catalog</title><img src='/delayed' alt='Loading'>")
        }
        let title: String
        switch path {
        case "/next": title = "Second page"
        case "/child": title = "Child page"
        default: title = "First page"
        }
        return (html, """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title><style>body {font: 18px system-ui; padding: 1rem} a {display:block; padding: 1rem 0}</style>
        <h1>\(title)</h1>
        <a href="/next">Next page</a>
        <a href="/child" target="_blank">Open child</a>
        <a href="/sample.txt" download>Download file</a>
        <a href="/sample.txt">Attachment</a>
        <a href="/sample.txt" target="_blank">New report</a>
        <script>document.body.dataset.ran = "yes"</script>
        """)
    }

    /// Fixed-size layout work on each load. The two animation-frame callbacks
    /// put the measurement after the first rendering opportunity.
    private static let workload = """
    <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Building</title><style>
      body { margin:0; font:14px system-ui; } main { display:grid; grid-template-columns:repeat(3, 1fr); gap:4px }
      article { padding:8px; border:1px solid #aaa; border-radius:6px } .marked { background:#afebdc }
    </style><main></main><script>
    const root = document.querySelector("main"), fragment = document.createDocumentFragment();
    for (let i=0; i<600; ++i) {
        const item = document.createElement("article");
        item.textContent = "Item " + i;
        fragment.appendChild(item);
    }
    root.appendChild(fragment);
    requestAnimationFrame(() => {
        const start = performance.now();
        for (let i=0; i<600; i+=3) root.children[i].classList.toggle("marked");
        const height = root.offsetHeight;
        const update = performance.now() - start;
        requestAnimationFrame(() => {
            window.result = [performance.now(), update, height, root.childElementCount];
            document.title = "Rendered";
        });
    });
    </script>
    """
}
