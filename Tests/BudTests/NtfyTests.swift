import Foundation
import Network
import Testing
@testable import Bud

@Suite struct NtfyAddressTests {
    @Test func acceptsPastedAddresses() throws {
        #expect(try NtfyAddress.parse(server: "", topic: "deploys") == ("https://ntfy.sh", "deploys"))
        #expect(try NtfyAddress.parse(server: "https://ntfy.sh", topic: "https://push.example.com/ci/") == ("https://push.example.com", "ci"))
        #expect(try NtfyAddress.parse(server: "", topic: "ntfy.sh/a_b-1") == ("https://ntfy.sh", "a_b-1"))
        #expect(try NtfyAddress.parse(server: "", topic: "ntfy://host.example/x") == ("https://host.example", "x"))
        #expect(try NtfyAddress.parse(server: "http://192.168.1.5:8080/", topic: "home") == ("http://192.168.1.5:8080", "home"))
    }

    @Test(arguments: [
        ("https://ntfy.sh", "has space", NtfyAddress.Invalid.topic), ("https://ntfy.sh", "", .topic),
        ("http://push.example.com", "x", .insecure), ("ftp://a.b", "x", .server),
        ("https://user:pw@a.b", "x", .server), ("http://8.8.8.8", "x", .insecure),
    ])
    func rejects(_ server: String, _ topic: String, _ expected: NtfyAddress.Invalid) {
        #expect(throws: expected) { _ = try NtfyAddress.parse(server: server, topic: topic) }
    }
}

@Suite struct NtfyEventTests {
    @Test func parsesMessage() {
        let line = #"{"id":"a1","time":1798157704,"event":"message","topic":"ci","title":"Release","message":"done","priority":4,"tags":["web","rocket"],"click":"https://example.com/x"}"#
        guard case .message(let m) = NtfyEvent.parse(line) else { Issue.record("should be a message"); return }
        #expect(m.title == "Release" && m.message == "done" && m.priority == 4)
        #expect(m.emoji == "🚀" && m.click?.host == "example.com")
    }

    @Test func dropsUnsafeLinksAndDefaultsPriority() {
        let line = #"{"id":"a1","time":1,"event":"message","topic":"ci","message":"m","click":"file:///etc/passwd"}"#
        guard case .message(let m) = NtfyEvent.parse(line) else { Issue.record("should be a message"); return }
        #expect(m.click == nil && m.priority == 3 && m.title == nil)
    }

    @Test func otherLines() {
        #expect(NtfyEvent.parse(#"{"id":"o","time":1,"event":"open","topic":"ci"}"#) == .open)
        #expect(NtfyEvent.parse(#"{"id":"k","time":1,"event":"keepalive","topic":"ci"}"#) == .other)
        #expect(NtfyEvent.parse("<!doctype html>") == nil)
    }

    @Test func backoffGrowsAndIsCapped() {
        #expect([1, 2, 3, 20].map(NtfyClient.backoff(failures:)) == [2, 4, 8, 300])
    }
}

/// A small HTTP server that gives every connection a canned response and closes it (or keeps it open).
private final class StubServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "stub")
    private var seen: [String] = []

    /// `respond`: request text → (status, lines, close the connection?)
    init(respond: @escaping @Sendable (_ request: String) -> (Int, [String], Bool)) throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [weak self, queue] c in
            c.start(queue: queue)
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                self?.seen.append(request)
                let (code, lines, close) = respond(request)
                let out = "HTTP/1.1 \(code) X\r\nContent-Type: application/x-ndjson\r\nConnection: close\r\n\r\n" + lines.map { $0 + "\n" }.joined()
                c.send(content: Data(out.utf8), completion: .contentProcessed { _ in if close { c.cancel() } })
            }
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2)
    }

    var url: String { "http://127.0.0.1:\(listener.port!.rawValue)" }
    var requests: [String] { queue.sync { seen } }
    func stop() { listener.cancel() }
}

@MainActor @Suite struct NtfyClientTests {
    final class Memory: @unchecked Sendable { var tokens: [String: String] = [:] }

    func makeClient(_ memory: Memory = Memory()) -> (NtfyClient, UserDefaults) {
        let d = MemoryDefaults()
        let store = NtfyTokenStore(read: { memory.tokens[$0] }, save: { memory.tokens[$0] = $1 }, delete: { memory.tokens[$0] = nil })
        return (NtfyClient(defaults: d, tokens: store), d)
    }

    func wait(_ what: String, until condition: () -> Bool) async {
        for _ in 0..<250 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(condition(), "timed out: \(what)")
    }

    nonisolated static func msg(_ id: String, _ topic: String, time: Int = 2_000_000_000) -> String {
        #"{"id":"\#(id)","time":\#(time),"event":"message","topic":"\#(topic)","message":"\#(id)"}"#
    }
    nonisolated static let open = #"{"id":"o","time":1,"event":"open","topic":"t"}"#

    @Test func followsSeveralServersAtOnce() async throws {
        let a = try StubServer { r in (200, [Self.open, Self.msg("a1", r.contains("/ci/") ? "ci" : "home")], false) }
        let b = try StubServer { _ in (200, [Self.open, Self.msg("b1", "backup")], false) }
        defer { a.stop(); b.stop() }
        let (client, _) = makeClient()
        var batches: [[NtfyItem]] = []
        client.onMessages = { batches.append($0) }
        try client.add(server: a.url, topic: "ci", name: "CI", token: nil)
        try client.add(server: a.url, topic: "home", name: nil, token: nil)
        try client.add(server: b.url, topic: "backup", name: nil, token: nil)
        await wait("three messages") { batches.flatMap { $0 }.count == 3 }
        #expect(Set(client.history.map(\.source)) == ["CI", "home", "backup"])
        #expect(client.status.values.allSatisfy { $0 == .connected })
        #expect(client.unreadCount == 3)
        client.toggleMuted(client.subscriptions[0].id)
        #expect(client.unreadCount == 2)                // a muted topic does not count
        client.markAllRead()
        #expect(client.unreadCount == 0)
        client.subscriptions.map(\.id).forEach(client.remove)
        #expect(client.history.isEmpty)
    }

    @Test func reconnectsWithoutRepeatingMessages() async throws {
        // The server sends the same message on every connection and closes it
        let s = try StubServer { _ in (200, [Self.open, Self.msg("m1", "t")], true) }
        defer { s.stop() }
        let (client, d) = makeClient()
        try client.add(server: s.url, topic: "t", name: nil, token: nil)
        await wait("reconnect") { s.requests.count >= 2 }
        #expect(client.history.count == 1)
        #expect(s.requests[1].contains("since=2000000000"))   // asks from where it left off
        // Subscriptions and seen messages are remembered when the app is opened again
        let saved = NtfyClient(defaults: d, tokens: .init(read: { _ in nil }, save: { _, _ in }, delete: { _ in }))
        #expect(saved.subscriptions.first?.recentIds == ["m1"])
        client.remove(client.subscriptions[0].id)
    }

    @Test func sendsTokenAndReportsRejection() async throws {
        let s = try StubServer { r in r.contains("Authorization: Bearer tk_right") ? (200, [Self.open], false) : (403, [], true) }
        defer { s.stop() }
        let memory = Memory()
        let (client, d) = makeClient(memory)
        try client.add(server: s.url, topic: "good", name: nil, token: "tk_right")
        try client.add(server: s.url, topic: "bad", name: nil, token: nil)
        let ids = client.subscriptions.map(\.id)
        await wait("statuses") { client.status[ids[0]] == .connected && client.status[ids[1]] == .unauthorized }
        // The token is not written to the settings file and is deleted with the subscription
        #expect(!String(decoding: d.data(forKey: "ntfySubscriptions") ?? Data(), as: UTF8.self).contains("tk_right"))
        ids.forEach(client.remove)
        #expect(memory.tokens.isEmpty)
    }

    @Test func nonNtfyServerIsReported() async throws {
        let s = try StubServer { _ in (200, ["<!doctype html>"], true) }
        defer { s.stop() }
        let (client, _) = makeClient()
        try client.add(server: s.url, topic: "t", name: nil, token: nil)
        let id = client.subscriptions[0].id
        await wait("error") { client.status[id] == .failed("not an ntfy server") }
        client.remove(id)
    }
}
