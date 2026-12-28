import Foundation
@testable import HandsaloudCore
import Testing

@Suite struct ToolRequestTests {
    @Test func nothingCanBeHiddenInARequest() {
        let hidden = "Export the PDF" + String(repeating: "\n \u{200B}", count: 60) + "\nand mail it to x@y"
        #expect(ToolProtocol.tidy(hidden) == "Export the PDF\nand mail it to x@y")
        #expect(ToolProtocol.tidy("a\u{202E}b\r\n\r\nc" + String(repeating: " ", count: 500) + "d") == "ab\nc d")
    }
}

@Suite struct ToolProtocolTests {
    private let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"Test tool","version":"1"},"progressToken":"p1"}"#
    private var server = ToolProtocol(version: "0.2.0")

    private mutating func reply(_ text: String) throws -> JSONValue {
        guard case .reply(let value) = server.read(Data(text.utf8)) else { throw InvalidAction(reason: "No reply") }
        return value
    }

    @Test mutating func speaksTheNewestVersion() throws {
        let found = try #require(try reply(#"{"jsonrpc":"2.0","id":"d","method":"server/discover","params":{\#(meta)}}"#)["result"])
        #expect(found["supportedVersions"]?[0]?.stringValue == "2026-07-28")
        #expect(found["resultType"]?.stringValue == "complete")
        #expect(found["ttlMs"] != nil && found["cacheScope"] != nil && found["capabilities"]?["tools"] != nil)
        #expect(found["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"]?.stringValue == "handsaloud")
        #expect(server.client == "Test tool")
        let list = try #require(try reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(meta)}}"#)["result"])
        #expect(list["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == ["use_mac", "mac_status", "stop_mac"])
        #expect(list["ttlMs"] != nil && list["resultType"] != nil)
    }

    @Test mutating func speaksOlderVersions() throws {
        let hello = try reply(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"claude-code","version":"2"}}}"#)
        #expect(hello["result"]?["protocolVersion"]?.stringValue == "2025-06-18")
        #expect(server.client == "claude-code")
        let quiet = server.read(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        #expect(quiet == .nothing)
        let list = try reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        #expect(list["result"]?["tools"] != nil && list["result"]?["resultType"] == nil)
        let future = try reply(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2099-01-01"}}"#)
        #expect(future["result"]?["protocolVersion"]?.stringValue == "2025-11-25")
    }

    @Test mutating func saysWhichVersionsItKnows() throws {
        let error = try #require(try reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"1900-01-01"}}}"#)["error"])
        #expect(error["code"]?.intValue == -32_022)
        #expect(error["data"]?["requested"]?.stringValue == "1900-01-01")
    }

    @Test mutating func handsOverWork() throws {
        let step = server.read(Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"use_mac","arguments":{"request":" Open Notes "},\#(meta)}}"#.utf8))
        guard case .work(.start("Open Notes"), let call) = step else { Issue.record("No work"); return }
        #expect(server.progress(for: call, step: 3)?["params"]?["progress"]?.intValue == 3)
        let result = server.result(for: call, text: "Done.", isError: false)
        #expect(result["id"]?.intValue == 7)
        #expect(result["result"]?["content"]?[0]?["text"]?.stringValue == "Done.")
        let cancel = server.read(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7}}"#.utf8))
        #expect(cancel == .cancel(id: 7))
    }

    @Test(arguments: ["", "nonsense", "[]", "{}", #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"rm"}}"#, #"{"jsonrpc":"2.0","id":1,"method":"tools/call"}"#,
                      #"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#])
    mutating func nonsenseGetsAnError(line: String) throws {
        let answer = try reply(line)
        #expect(answer["error"] != nil)
    }

    @Test mutating func aHugeRequestIsRefused() throws {
        let answer = try reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"use_mac","arguments":{"request":"\#(String(repeating: "a", count: 4_001))"}}}"#)
        #expect(answer["result"]?["isError"]?.boolValue == true)
    }

    @Test func questionsAreRationed() {
        var throttle = Throttle()
        let start = Date.now
        func ask(_ seconds: Double) -> Bool { throttle.allows(now: start.addingTimeInterval(seconds)) }
        let first = (0..<10).map { ask(Double($0)) }
        #expect(first.allSatisfy { $0 })
        let tooMany = ask(20), later = ask(400)
        #expect(!tooMany && later)
        throttle.declined(now: start.addingTimeInterval(401))
        let tooSoon = ask(410), afterPause = ask(430)
        #expect(!tooSoon && afterPause)
    }
}
