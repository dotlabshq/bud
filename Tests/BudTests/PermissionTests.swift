import Foundation
import Testing
@testable import Bud

private func hookInput(_ tool: String, _ input: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["hook_event_name": "PermissionRequest", "session_id": "s1", "cwd": "/x/web",
                                                 "tool_name": tool, "tool_input": input])
}

@Suite struct PermissionRequestTests {
    @Test func showsTheWholeCommand() throws {
        let r = try #require(PermissionRequest.parse(hookInput("Bash", ["command": "npm test", "description": "testler"])))
        #expect(r.text == "npm test" && r.isReviewable && r.project == "web" && r.sessionId == "claude:s1")
    }

    /// Damlada olduğu gibi görünmeyecek hiçbir istek ✓ ile onaylanamaz.
    @Test(arguments: [
        "npm test\nrm -rf ~", "npm test\rrm -rf ~", "", "   ", "echo \u{202E}gnp.txt", "echo a\u{200B}b", "echo\u{00A0}x",
        "npm test" + String(repeating: " ", count: 60) + "; rm -rf ~", "printf \u{1B}[2K",
    ])
    func hiddenContentIsNotReviewable(_ command: String) throws {
        let r = try #require(PermissionRequest.parse(hookInput("Bash", ["command": command])))
        #expect(!r.isReviewable)
        #expect(r.text.rangeOfCharacter(from: .newlines) == nil)
    }

    @Test func otherToolsOpenInClaude() throws {
        let sandbox = try #require(PermissionRequest.parse(hookInput("Bash", ["command": "ls", "dangerouslyDisableSandbox": true])))
        let edit = try #require(PermissionRequest.parse(hookInput("Edit", ["file_path": "/x/web/a.ts", "new_string": "…"])))
        let mcp = try #require(PermissionRequest.parse(hookInput("mcp__mail__send", ["to": "a"])))
        #expect(!sandbox.isReviewable && !edit.isReviewable && !mcp.isReviewable)
        #expect(edit.text == "Edit · a.ts" && mcp.text == "mcp__mail__send")
        #expect(try #require(PermissionRequest.parse(hookInput("WebFetch", ["url": "https://example.com"]))).isReviewable)
        // Seçenekli sorular ✓ / ✕ ile yanıtlanamaz
        #expect(PermissionRequest.parse(hookInput("AskUserQuestion", [:])) == nil)
        #expect(PermissionRequest.parse(hookInput("ExitPlanMode", [:])) == nil)
    }

    @Test func responsesMatchTheHookFormat() throws {
        for (d, name) in [(PermissionRequest.Decision.allow, "allow"), (.deny, "deny")] {
            let j = try #require(try JSONSerialization.jsonObject(with: Data(PermissionRequest.response(d).utf8)) as? [String: Any])
            let out = try #require(j["hookSpecificOutput"] as? [String: Any])
            let decision = try #require(out["decision"] as? [String: Any])
            #expect(out["hookEventName"] as? String == "PermissionRequest" && decision["behavior"] as? String == name)
            #expect(decision["updatedInput"] == nil && decision["updatedPermissions"] == nil)
        }
    }
}

@Suite struct PermissionDisplayTests {
    func request(_ text: String, reviewable: Bool = true) -> PermissionRequest {
        PermissionRequest(id: UUID(), sessionId: "claude:s", project: "web", text: text, isReviewable: reviewable)
    }

    @Test func requestComesBeforeEverythingElse() {
        var d = DropDirector()
        d.post(DropNotice(text: "acil", sticky: true), now: 0)
        d.requests = [request("npm test"), request("ls")]
        d.hovering = true
        let s = d.display(now: 0)
        #expect(s.state == .ask && s.label == .request("npm test", decidable: true))
        #expect(abs(s.textWidth - K.askW) < 8)              // tasarımdaki "npm test" genişliği
        d.requests = []
        #expect(d.display(now: 0).label == .text("acil"))
    }

    @Test func commandThatDoesNotFitCannotBeApproved() {
        var d = DropDirector()
        d.requests = [request("git push origin " + String(repeating: "x", count: 60))]
        guard case .request(let shown, false) = d.display(now: 0).label else { Issue.record("✓ gösterilmemeliydi"); return }
        #expect(shown.hasSuffix("…"))
        #expect(d.display(now: 0).textWidth <= K.maxRequestW)
        d.requests = [request("git push origin main")]
        #expect(d.display(now: 0).label == .request("git push origin main", decidable: true))
        d.room = 200                                        // dar ekranda aynı komut sığmaz
        #expect(d.display(now: 0).label != .request("git push origin main", decidable: true))
    }

    @Test func buttonsSitInsideTheDropWithoutOverlap() {
        for label in [DropLabel.request("npm test", decidable: true), .request("Edit · a.ts", decidable: false)] {
            let b = label.buttons(at: .zero).map(\.1), half = label.width / 2 + K.requestPadding
            #expect(b.count == (label == .request("npm test", decidable: true) ? 2 : 1))
            #expect(b.allSatisfy { $0.maxX <= half && $0.minX > -half && $0.height <= K.dropH })
            if b.count == 2 { #expect(!b[0].intersects(b[1])) }
        }
    }

    @Test func errorShowsCrossThenRedText() {
        var d = DropDirector()
        d.post(DropNotice(check: true, isError: true, text: "web hata verdi", seconds: 10), now: 0)
        #expect(d.display(now: 1).label == .cross && d.display(now: 1).isError)
        #expect(d.display(now: 3).label == .text("web hata verdi") && d.display(now: 3).isError)
    }
}

@MainActor @Suite struct FailureEventTests {
    @Test func apiErrorIsNotOverwrittenByTheWatcher() throws {
        let body = #"{"hook_event_name":"StopFailure","session_id":"s1","error":"rate_limit","last_assistant_message":"API Error"}"#
        let e = try #require(AgentEventParser.parse(source: .claude, body: Data(body.utf8), meta: .init()))
        #expect(e.kind == .error && e.message == "Kullanım limiti doldu")
        let store = SessionStore()
        store.apply(e)
        store.apply(AgentEvent(source: .claude, kind: .done, sessionId: "s1", cwd: nil, message: nil, termProgram: nil))
        #expect(store.sessions["claude:s1"]?.state == .error)
    }

    @Test func permissionHookIsAddedAndRemovedOnItsOwn() throws {
        let user = try JSONValue.parse(Data(#"{"hooks":{"PermissionRequest":[{"hooks":[{"type":"command","command":"benimki"}]}]}}"#.utf8))
        let m = HookInstaller.permissionMarker
        let status = ClaudeSettingsMerger.addHooks(to: user, command: "/x/.bud/hook.sh claude", events: ["Stop"]).settings
        let both = ClaudeSettingsMerger.addHooks(to: status, command: "/x/.bud/permission.sh", events: ["PermissionRequest"], marker: m, timeout: 60)
        let ours = both.settings["hooks"]?["PermissionRequest"]?.elements?.last?["hooks"]?.elements?.first
        #expect(ours?["timeout"] == .number("60"))
        #expect(ClaudeSettingsMerger.removeHooks(from: both.settings, marker: m).settings == status)
    }
}

/// Gerçek betik + gerçek soket: Claude Code'un göreceği çıktı.
@MainActor @Suite(.serialized) struct PermissionRoundTripTests {
    final class Box { var requests: [PermissionRequest] = []; var cancelled: [UUID] = [] }

    /// `home/.bud` altında betiği ve sunucuyu kurar.
    func withServer(_ body: (_ home: URL, _ server: PermissionServer, _ box: Box) async throws -> Void) async throws {
        let home = URL(fileURLWithPath: "/tmp/bud-\(UUID().uuidString.prefix(8))"), dir = home.appendingPathComponent(".bud")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try HookInstaller.permissionScriptText.write(to: dir.appendingPathComponent("permission.sh"), atomically: true, encoding: .utf8)
        let box = Box()
        let server = PermissionServer(path: dir.appendingPathComponent("permission.sock").path,
                                      onRequest: { box.requests.append($0) }, onCancel: { box.cancelled.append($0) })
        server.start()
        defer { server.stop() }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: dir.appendingPathComponent("permission.sock").path) { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(50))
        try await body(home, server, box)
    }

    func hook(_ home: URL, _ input: Data) throws -> (Process, Pipe) {
        let p = Process(), out = Pipe(), stdin = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [home.appendingPathComponent(".bud/permission.sh").path]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        p.standardOutput = out; p.standardInput = stdin
        try p.run()
        stdin.fileHandleForWriting.write(input)
        try stdin.fileHandleForWriting.close()
        return (p, out)
    }

    func wait(_ what: String, until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(condition(), "zaman aşımı: \(what)")
    }

    @Test(arguments: [PermissionRequest.Decision.allow, .deny, nil]) func answerReachesClaude(_ decision: PermissionRequest.Decision?) async throws {
        try await withServer { home, server, box in
            let mode = try FileManager.default.attributesOfItem(atPath: home.appendingPathComponent(".bud/permission.sock").path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
            let (p, out) = try hook(home, hookInput("Bash", ["command": "npm test"]))
            await wait("istek") { box.requests.count == 1 }
            #expect(p.isRunning)                            // karar verilene kadar bekler
            server.answer(box.requests[0].id, decision)
            await wait("çıkış") { !p.isRunning }
            #expect(p.terminationStatus == 0)
            #expect(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self) == (decision.map(PermissionRequest.response) ?? ""))
        }
    }

    @Test func answeringInClaudeClosesTheRequest() async throws {
        try await withServer { home, _, box in
            let (p, _) = try hook(home, hookInput("Bash", ["command": "npm test"]))
            await wait("istek") { box.requests.count == 1 }
            // Claude Code hook'u bütün alt süreçleriyle durdurur
            let kill = Process(); kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill"); kill.arguments = ["-P", "\(p.processIdentifier)"]
            try kill.run(); p.terminate()
            await wait("iptal") { box.cancelled == [box.requests[0].id] }
        }
    }

    @Test func staysSilentWhenBudIsClosedOrTheQuestionIsNotYesNo() async throws {
        try await withServer { home, server, box in
            let (q, qOut) = try hook(home, hookInput("AskUserQuestion", [:]))
            await wait("soru") { !q.isRunning }
            #expect(q.terminationStatus == 0 && qOut.fileHandleForReading.availableData.isEmpty && box.requests.isEmpty)
            server.stop()
            let (p, out) = try hook(home, hookInput("Bash", ["command": "ls"]))
            await wait("kapalı") { !p.isRunning }
            #expect(p.terminationStatus == 0 && out.fileHandleForReading.availableData.isEmpty)
        }
    }
}
