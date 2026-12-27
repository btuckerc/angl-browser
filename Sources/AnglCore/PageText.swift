import Foundation

/// The Blood tools of `blood/`: a page's HTML as Markdown, and Markdown as HTML. Pages are hostile
/// input and angl holds an unlocked vault, so each run is a child process under a sandbox that
/// lets it read the system's libraries and nothing else.
public struct PageText: Sendable {
    public enum Mode: String, Sendable {
        /// The page's article with links instead of footnotes, for `html(markdown:)`.
        case reader
        /// The page's article.
        case page
        /// All of a fragment.
        case selection
    }

    public enum Failure: Error, Equatable { case tooLarge, timedOut, failed(Int32) }

    /// What a tool reads at most, and what angl takes from one.
    static let limit = 32 << 20
    let directory: URL
    let timeout: TimeInterval

    public init(directory: URL, timeout: TimeInterval = 10) {
        self.directory = directory
        self.timeout = timeout
    }

    public func markdown(html: String, url: String, mode: Mode) async throws -> String {
        let address = url.replacingOccurrences(of: "\n", with: "")
        guard html.utf8.count <= Self.limit - 1 << 16 else { throw Failure.tooLarge }
        var input = Data("\(mode.rawValue)\n\(address)\n".utf8)
        input.append(contentsOf: html.utf8)
        return try await run("angl-markdown", input)
    }

    public func html(markdown: String) async throws -> String {
        guard markdown.utf8.count <= Self.limit else { throw Failure.tooLarge }
        return try await run("angl-article", Data(markdown.utf8))
    }

    static let profile = """
        (version 1)
        (deny default)
        (allow process-exec (literal (param "TOOL")))
        (allow file-read* (literal (param "TOOL")) (literal "/") (subpath "/usr/lib") (subpath "/System/Library")
            (subpath "/System/Volumes/Preboot/Cryptexes"))
        """

    private func run(_ tool: String, _ data: Data) async throws -> String {
        guard data.count <= Self.limit else { throw Failure.tooLarge }
        // The sandbox compares real paths.
        guard let path = realpath(directory.appendingPathComponent(tool).path, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(path) }
        let executable = String(cString: path)
        let timeout = timeout
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try Self.exec(executable, data, timeout) })
            }
        }
    }

    private static func exec(_ tool: String, _ input: Data, _ timeout: TimeInterval) throws -> String {
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-D", "TOOL=\(tool)", "-p", profile, tool]
        p.environment = [:]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        let writer = stdin.fileHandleForWriting
        // A tool that dies early must fail the write, not kill angl with SIGPIPE.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try p.run()
        let expired = Flag()
        let watchdog = DispatchWorkItem { if p.isRunning { expired.set(); kill(p.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: input)
            try? writer.close()
        }
        var output = Data()
        while let part = try? stdout.fileHandleForReading.read(upToCount: 1 << 16), !part.isEmpty {
            output.append(part)
            if output.count > limit { kill(p.processIdentifier, SIGKILL); break }
        }
        p.waitUntilExit()
        watchdog.cancel()
        if expired.isSet { throw Failure.timedOut }
        guard output.count <= limit else { throw Failure.tooLarge }
        guard p.terminationReason == .exit, p.terminationStatus == 0 else { throw Failure.failed(p.terminationStatus) }
        return String(decoding: output, as: UTF8.self)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }
}
