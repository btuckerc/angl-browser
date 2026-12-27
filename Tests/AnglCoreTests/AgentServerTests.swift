import Foundation
import Testing
@testable import AnglCore

struct AgentServerTests {
    private func ask(_ server: AgentServer, _ json: String) throws -> [String: Any] {
        let data = try #require(server.answer(Data(json.utf8)))
        #expect(!data.contains(10))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func bothGenerationsOfClientsAreServed() throws {
        let server = AgentServer(version: "1") { tool, arguments in AgentServer.text("\(tool) \(arguments["ref"] ?? "")") }
        let old = try ask(server, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"x","version":"1"}}}"#)
        #expect((old["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18")
        let unknown = try ask(server, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2099-01-01"}}"#)
        #expect((unknown["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-11-25")
        #expect(server.answer(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)

        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        let found = try #require(try ask(server, "{\"jsonrpc\":\"2.0\",\"id\":\"d\",\"method\":\"server/discover\",\"params\":{\(meta)}}")["result"] as? [String: Any])
        #expect(found["supportedVersions"] as? [String] == ["2026-07-28"] && found["resultType"] as? String == "complete" && found["ttlMs"] != nil)
        let list = try #require(try ask(server, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{\(meta)}}")["result"] as? [String: Any])
        #expect((list["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["page", "article", "screenshot", "click", "fill", "scroll", "navigate"])
        let call = try #require(try ask(server, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"click\",\"arguments\":{\"ref\":\"e5\"},\(meta)}}")["result"] as? [String: Any])
        #expect((call["content"] as? [[String: Any]])?.first?["text"] as? String == "click e5" && call["isError"] as? Bool == false)
    }

    @Test func nonsenseGetsAnError() throws {
        let server = AgentServer(version: "1") { _, _ in Issue.record("called"); return [:] }
        func code(_ json: String) throws -> Int? { (try ask(server, json)["error"] as? [String: Any])?["code"] as? Int }
        #expect(try code("{") == -32700)
        #expect(try code(#"{"id":1,"method":"resources/list"}"#) == -32601)
        #expect(try code(#"{"id":1,"method":"tools/call","params":{"name":"evaluate"}}"#) == -32602)
        #expect(try code(#"{"id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"1900-01-01"}}}"#) == -32022)
    }

    @Test func aShareIsOneHostAndNotItsNeighbours() throws {
        func url(_ s: String) -> URL { URL(string: s)! }
        let shop = try #require(SharedSite(url("https://www.shop.test/cart")))
        #expect(shop.host == "shop.test")
        for yes in ["https://shop.test/", "https://WWW.shop.test:443/x?y"] { #expect(shop.covers(url(yes)), "\(yes)") }
        for no in ["http://shop.test/", "https://mail.shop.test/", "https://shop.test:8443/", "https://shop.test.evil.test/", "https://evil.test/shop.test", "about:blank", "file:///etc/hosts",
                   "https://shop.test@evil.test/"] { #expect(!shop.covers(url(no)), "\(no)") }
        #expect(!shop.covers(nil))
        let local = try #require(SharedSite(url("http://localhost:3000/")))
        #expect(local.covers(url("http://localhost:3000/a")) && !local.covers(url("http://localhost:8080/")) && !local.covers(url("http://localhost/")))
        for not in ["angl://settings", "file:///tmp/a.html", "data:text/html,x"] { #expect(SharedSite(url(not)) == nil) }
    }

    @Test func theSocketIsPrivateAndGoesWithTheShare() async throws {
        let folder = URL(fileURLWithPath: "/tmp/angl-test-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let at = folder.appendingPathComponent("s")
        #expect(AgentLink.ask(Data("x".utf8), at: at) == nil)
        let link = try AgentLink(at: at) { request in Data((String(decoding: request, as: UTF8.self) + "!").utf8) }
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        // Several at once, and more than a socket holds.
        let long = Data(repeating: 97, count: 900_000)
        let sizes = await withTaskGroup(of: Int?.self) { group in
            for _ in 0..<6 { group.addTask { await Task.detached { AgentLink.ask(long, at: at)?.count }.value } }
            return await group.reduce(into: [Int?]()) { $0.append($1) }
        }
        #expect(sizes == Array(repeating: 900_001, count: 6))
        #expect(AgentLink.ask(Data(repeating: 97, count: AgentLink.limit + 100_000), at: at, timeout: 5)?.isEmpty == true)
        link.stop()
        #expect(!FileManager.default.fileExists(atPath: at.path))
        #expect(AgentLink.ask(Data("x".utf8), at: at) == nil)
    }

    @Test func onlyWhatIsNewIsTold() {
        #expect(PageChange.describe(from: ["a", "b", "b"], to: ["a", "b", "c"]) == "+ c\n- b")
        #expect(PageChange.describe(from: ["a"], to: ["a"]) == "Nothing on the page changed.")
        #expect(PageChange.describe(from: [], to: (0..<100).map(String.init), limit: 2) == "+ 0\n+ 1\n  (98 more; see page)")
    }
}
