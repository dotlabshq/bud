import Foundation
import Testing
@testable import Bud
import IOKit.pwr_mgt

// We use swift-testing: `swift test` works with the Command Line Tools alone, without Xcode.

@Suite struct AgentEventParserTests {
    let meta = AgentEventParser.Meta(cwd: "/Users/me/projects/api", termProgram: "iTerm.app")

    @Test func claudeStopIsDone() {
        let body = #"{"hook_event_name":"Stop","session_id":"s1","cwd":"/Users/me/projects/web"}"#
        let e = AgentEventParser.parse(source: .claude, body: Data(body.utf8), meta: meta)
        #expect(e?.kind == .done)
        #expect(e?.sessionId == "s1")
        #expect(e?.project == "web")
    }

    @Test func claudeNotificationIsWaiting() {
        let body = #"{"hook_event_name":"Notification","session_id":"s1","message":"Claude needs your permission to use Bash"}"#
        let e = AgentEventParser.parse(source: .claude, body: Data(body.utf8), meta: meta)
        #expect(e?.kind == .waiting)
        #expect(e?.message == "Claude needs your permission to use Bash")
        #expect(e?.project == "api") // without cwd, the folder from the header
    }

    @Test func unknownClaudeEventIgnored() {
        let body = #"{"hook_event_name":"SomethingNew"}"#
        #expect(AgentEventParser.parse(source: .claude, body: Data(body.utf8), meta: meta) == nil)
    }

    @Test func codexTurnComplete() {
        let body = #"{"type":"agent-turn-complete","last-assistant-message":"Tamam"}"#
        let e = AgentEventParser.parse(source: .codex, body: Data(body.utf8), meta: meta)
        #expect(e?.kind == .done)
        #expect(e?.message == "Tamam")
    }
}

@Suite struct HTTPRequestTests {
    @Test func parsesCompleteRequest() throws {
        let raw = "POST /event/claude HTTP/1.1\r\nHost: x\r\nX-Bud-Token: abc\r\nContent-Length: 2\r\n\r\n{}"
        let r = try HTTPRequest.parse(Data(raw.utf8))
        #expect(r?.method == "POST")
        #expect(r?.path == "/event/claude")
        #expect(r?.headers["x-bud-token"] == "abc")
        #expect(r?.body == Data("{}".utf8))
    }

    @Test func waitsForFullBody() throws {
        let raw = "POST /event/claude HTTP/1.1\r\nContent-Length: 10\r\n\r\n{}"
        #expect(try HTTPRequest.parse(Data(raw.utf8)) == nil)
    }

    /// A negative Content-Length used to crash the app when building the range.
    @Test(arguments: ["-1", "abc", "99999999999", "9223372036854775807"])
    func rejectsInvalidContentLength(_ value: String) {
        let raw = "POST /event/claude HTTP/1.1\r\nContent-Length: \(value)\r\n\r\n"
        #expect(throws: HTTPRequest.ParseError.self) { try HTTPRequest.parse(Data(raw.utf8)) }
    }
}

@Suite struct JSONValueTests {
    @Test func roundTripKeepsOrderAndFormat() throws {
        // The format Claude Code writes: JSON.stringify(x, null, 2) + "\n"
        let text = """
        {
          "model": "opus",
          "env": {
            "Z": "1",
            "A": "2"
          },
          "n": 1.50,
          "big": 12345678901234567890,
          "list": [],
          "obj": {},
          "s": "çğü \\"quote\\" \\\\ \\n 🧊",
          "ok": true,
          "nothing": null
        }
        """
        let value = try JSONValue.parse(Data(text.utf8))
        #expect(value.serialized() == text)
    }

    @Test func keepsFoundationStyleSeparator() throws {
        let text = "{\n  \"a\" : {\n    \"b\" : [\n      1\n    ]\n  }\n}"
        let (value, sep) = try JSONValue.parseWithStyle(Data(text.utf8))
        #expect(sep == " : ")
        #expect(value.serialized(keySeparator: sep) == text)
    }

    @Test func decodesEscapesAndSurrogates() throws {
        let v = try JSONValue.parse(Data(#"{"a":"ç🧊\/"}"#.utf8))
        #expect(v["a"]?.stringValue == "ç🧊/")
    }

    @Test(arguments: ["", "{", "{\"a\":}", "[1,]", "{} x", "01x", "\"\u{01}\""])
    func rejectsInvalid(_ text: String) {
        #expect(throws: JSONValue.ParseError.self) { try JSONValue.parse(Data(text.utf8)) }
    }

    @Test func subscriptUpdatesInPlaceAndAppends() {
        var v: JSONValue = .object([.init(key: "a", value: .number("1")), .init(key: "b", value: .number("2"))])
        v["a"] = .number("9")
        v["c"] = .null
        v["b"] = nil
        #expect(v.members?.map(\.key) == ["a", "c"])
        #expect(v["a"] == .number("9"))
    }
}

@Suite struct InstallerLogicTests {
    let command = "\"/x/.bud/hook.sh\" claude"
    let marker = ".bud/hook.sh"

    @Test func claudeMergeKeepsUserHooksAndIsIdempotent() throws {
        let user = try JSONValue.parse(Data(#"""
        {"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]},"zeta":1}
        """#.utf8))
        let first = ClaudeSettingsMerger.addHooks(to: user, command: command, events: ["Stop", "Notification"])
        #expect(first.changed)
        #expect(first.settings["hooks"]?["Stop"]?.elements?.count == 2)
        #expect(first.settings["model"]?.stringValue == "opus")
        // The user's key order is kept, the new event goes to the end
        #expect(first.settings.members?.map(\.key) == ["model", "hooks", "zeta"])
        #expect(first.settings["hooks"]?.members?.map(\.key) == ["Stop", "Notification"])

        let second = ClaudeSettingsMerger.addHooks(to: first.settings, command: command, events: ["Stop", "Notification"])
        #expect(!second.changed)

        let removed = ClaudeSettingsMerger.removeHooks(from: second.settings, marker: marker)
        #expect(removed.changed)
        #expect(removed.settings == user) // adding and removing gives back exactly the same file
    }

    @Test func removeWithoutOurHooksIsUnchanged() throws {
        let user = try JSONValue.parse(Data(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say"}]}]}}"#.utf8))
        let r = ClaudeSettingsMerger.removeHooks(from: user, marker: marker)
        #expect(!r.changed)
        #expect(r.settings == user)
    }

    @Test func codexNotifyInsertedAtTopAndConflictDetected() {
        let base = "model = \"gpt-5\"\n\n[mcp_servers.x]\ncommand = \"y\"\n"
        guard case .updated(let text) = CodexConfigEditor.addNotify(to: base, hookPath: "/x/.bud/hook.sh", marker: marker) else {
            Issue.record("should have been added"); return
        }
        #expect(text.hasPrefix("notify = [\"/x/.bud/hook.sh\", \"codex\"]"))
        #expect(CodexConfigEditor.addNotify(to: text, hookPath: "/x/.bud/hook.sh", marker: marker) == .unchanged)
        #expect(CodexConfigEditor.removeNotify(from: text, marker: marker) == base)

        let other = "notify = [\"terminal-notifier\"]\n" + base
        #expect(CodexConfigEditor.addNotify(to: other, hookPath: "/x/.bud/hook.sh", marker: marker) == .conflict)
    }
}

@Suite struct ClaudeSessionWatcherTests {
    func live(_ status: String, waitingFor: String? = nil, id: String = "s1") -> ClaudeLiveSession {
        ClaudeLiveSession(pid: 1, sessionId: id, cwd: "/Users/me/projects/web", status: status,
                          waitingFor: waitingFor, name: "Proje incelemesi")
    }

    @Test func parsesSessionFile() {
        let json = #"{"pid":9615,"sessionId":"abc","cwd":"/x/Bud","status":"waiting","waitingFor":"input needed","name":"Review","kind":"interactive"}"#
        let s = ClaudeLiveSession.parse(Data(json.utf8))
        #expect(s?.pid == 9615)
        #expect(s?.state == .waiting)
        #expect(s?.waitingMessage == "Review · Needs your answer")
        #expect(ClaudeLiveSession.parse(Data(#"{"pid":1}"#.utf8)) == nil)
    }

    @Test func existingSessionsAppearOnFirstScan() {
        let events = ClaudeSessionDiff.events(old: [:], new: ["a": live("busy", id: "a"), "b": live("waiting", id: "b"), "c": live("idle", id: "c")])
        #expect(events.map(\.kind) == [.working, .waiting, .idle])
        #expect(events.map(\.project) == ["web", "web", "web"])
    }

    @Test func transitionsBecomeEvents() {
        let busy = ["s1": live("busy")], idle = ["s1": live("idle")]
        let waiting = ["s1": live("waiting", waitingFor: "input needed")]
        #expect(ClaudeSessionDiff.events(old: busy, new: idle).map(\.kind) == [.done])
        #expect(ClaudeSessionDiff.events(old: busy, new: waiting).map(\.kind) == [.waiting])
        #expect(ClaudeSessionDiff.events(old: waiting, new: idle).map(\.kind) == [.idle])
        #expect(ClaudeSessionDiff.events(old: idle, new: busy).map(\.kind) == [.working])
        #expect(ClaudeSessionDiff.events(old: busy, new: busy).isEmpty)
        #expect(ClaudeSessionDiff.events(old: busy, new: [:]).map(\.kind) == [.sessionEnd])
    }

    @Test func deadProcessIsNotAlive() {
        #expect(ClaudeSessionWatcher.isAlive(getpid()))
        #expect(!ClaudeSessionWatcher.isAlive(0))
        #expect(!ClaudeSessionWatcher.isAlive(Int32.max))
    }
}

@MainActor @Suite struct SessionStoreTests {
    func event(_ kind: AgentEventKind, _ msg: String? = nil) -> AgentEvent {
        AgentEvent(source: .claude, kind: kind, sessionId: "s1", cwd: "/x/web", message: msg, termProgram: nil)
    }

    @Test func hookAndWatcherDuplicateAlertsOnce() {
        let store = SessionStore()
        var alerts: [AgentEventKind] = []
        store.onChange = { e, _ in if let e { alerts.append(e.kind) } }
        store.apply(event(.waiting, "Claude needs your permission"))   // hook
        store.apply(event(.waiting, "Needs your answer"))              // session watcher
        store.apply(event(.working))
        store.apply(event(.sessionEnd))
        store.apply(event(.sessionEnd))
        #expect(alerts == [.waiting, .working, .sessionEnd])
        #expect(store.sessions.isEmpty)
    }
}

@Suite struct ClaudeLimitsTests {
    let sample = #"""
    {"model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},
     "rate_limits":{"five_hour":{"used_percentage":23.4,"resets_at":1795000000},
                    "seven_day":{"used_percentage":95,"resets_at":1795400000}}}
    """#

    @Test func parsesStatuslineInput() throws {
        let l = try #require(ClaudeLimits.parse(statusline: Data(sample.utf8)))
        #expect(l.fiveHour?.usedPercent == 23.4)
        #expect(l.sevenDay?.resetsAt == Date(timeIntervalSince1970: 1795400000))
        #expect(l.statusLine == "Opus 5.5 · 5h 23% · week 95%")
    }

    @Test func missingRateLimitsIsEmpty() throws {
        let l = try #require(ClaudeLimits.parse(statusline: Data(#"{"model":{"display_name":"Sonnet"}}"#.utf8)))
        #expect(l.isEmpty)
        #expect(l.statusLine == "Sonnet")
        #expect(ClaudeLimits.parse(statusline: Data("nope".utf8)) == nil)
    }

    @Test func alertsOncePerThresholdAndResetsWithWindow() {
        var t = LimitAlertTracker()
        let r1 = Date(timeIntervalSince1970: 1_000_000), r2 = r1.addingTimeInterval(7 * 86400)
        func l(_ pct: Double, _ reset: Date) -> ClaudeLimits { ClaudeLimits(sevenDay: LimitWindow(usedPercent: pct, resetsAt: reset)) }
        #expect(t.check(l(50, r1)).isEmpty)
        #expect(t.check(l(82, r1)).map(\.threshold) == [80])
        #expect(t.check(l(85, r1)).isEmpty)
        #expect(t.check(l(95, r1)).map(\.threshold) == [90])   // 80 tekrar edilmez
        #expect(t.check(l(100, r1)).map(\.threshold) == [100])
        #expect(t.check(l(3, r2)).isEmpty)                      // yeni hafta
        #expect(t.check(l(81, r2)).map(\.threshold) == [80])
    }
}

@Suite struct EventServerLimitsTests {
    @Test func limitsEndpointRespondsWithStatusLine() async throws {
        let server = EventServer(token: "t", onEvent: { _ in })
        server.start(writePortFile: false)
        defer { server.stop() }
        try #require(server.port != 0)
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/limits/claude")!)
        req.httpMethod = "POST"
        req.setValue("t", forHTTPHeaderField: "X-Bud-Token")
        req.httpBody = Data(#"{"model":{"display_name":"Opus"},"rate_limits":{"five_hour":{"used_percentage":10}}}"#.utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == "Opus · 5h 10%")

        req.setValue("wrong", forHTTPHeaderField: "X-Bud-Token")
        let (_, bad) = try await URLSession.shared.data(for: req)
        #expect((bad as? HTTPURLResponse)?.statusCode == 401)
    }
}

@Suite struct MessageSummaryTests {
    @Test func stopHookLastMessageIsUsed() {
        let payload: [String: Any] = ["hook_event_name": "Stop", "session_id": "s1",
                                      "last_assistant_message": "## Summary\n\nFixed the `redirect` bug on the **login** page. Tests pass."]
        let body = try! JSONSerialization.data(withJSONObject: payload)
        let e = AgentEventParser.parse(source: .claude, body: body, meta: .init())
        #expect(MessageSummary.short(e?.message) == "Fixed the redirect bug on the login page.")
    }

    @Test(arguments: [
        ("Done.\nUpdated file_name.swift, added 3 tests.", "Done. Updated file_name.swift, added 3 tests."),
        ("- [README](README.md) refreshed\n- other", "README refreshed"),
        ("```swift\nlet x = 1\n```\nKod eklendi.", "Kod eklendi."),
        ("   \n\n", nil),
    ] as [(String, String?)])
    func summarizes(_ input: String, _ expected: String?) {
        #expect(MessageSummary.short(input) == expected)
    }

    @Test func truncatesAtWordBoundary() throws {
        let long = String(repeating: "word ", count: 40)
        let s = try #require(MessageSummary.short(long, limit: 30))
        #expect(s.count <= 30)
        #expect(s.hasSuffix("word…"))
    }

    @Test func formatsDuration() {
        #expect(MessageSummary.duration(5) == nil)
        #expect(MessageSummary.duration(45) == "45 s")
        #expect(MessageSummary.duration(4 * 60 + 12) == "4 min")
        #expect(MessageSummary.duration(65 * 60) == "1 h 5 min")
        #expect(MessageSummary.duration(120 * 60) == "2 h")
    }
}

@MainActor @Suite struct TurnDurationTests {
    func event(_ kind: AgentEventKind) -> AgentEvent {
        AgentEvent(source: .claude, kind: kind, sessionId: "s1", cwd: "/x/web", message: nil, termProgram: nil)
    }

    @Test func durationSurvivesWaitingAndDuplicateDone() throws {
        let store = SessionStore()
        store.apply(event(.working))
        let started = try #require(store.sessions["claude:s1"]?.workingSince)
        store.apply(event(.waiting))
        #expect(store.sessions["claude:s1"]?.workingSince == started)   // waiting for permission does not end the turn
        store.apply(event(.working))
        store.apply(event(.done))
        let d = try #require(store.sessions["claude:s1"]?.lastTurnDuration)
        store.apply(event(.done))                                         // second report, from the watcher
        #expect(store.sessions["claude:s1"]?.lastTurnDuration == d)
        #expect(store.sessions["claude:s1"]?.workingSince == nil)
    }

    @Test func doneWithoutStartHasNoDuration() {
        let store = SessionStore()
        store.apply(event(.done))
        #expect(store.sessions["claude:s1"]?.lastTurnDuration == nil)
    }
}

@Suite struct ClaudeUsageFetcherTests {
    let ist = TimeZone(identifier: "Europe/Istanbul")!
    var now: Date { // 17 November 2026 02:10 Istanbul
        var c = DateComponents(); c.year = 2026; c.month = 11; c.day = 17; c.hour = 2; c.minute = 10
        var cal = Calendar(identifier: .gregorian); cal.timeZone = ist
        return cal.date(from: c)!
    }

    @Test func parsesUsageOutput() throws {
        let out = """
        Warning: this sign-in can end at any time from now until 2026-11-17.
        You are currently using your subscription to power your Claude Code usage

        Current session: 31% used · resets Nov 17 at 5:19am (Europe/Istanbul)
        Current week (all models): 96% used · resets Nov 18 at 4:59pm (Europe/Istanbul)
        Current week (Fable): 78% used · resets Nov 18 at 4:59pm (Europe/Istanbul)

        What's contributing to your usage?
        """
        let l = try #require(ClaudeUsageFetcher.parse(out, now: now))
        #expect(l.fiveHour?.usedPercent == 31)
        #expect(l.sevenDay?.usedPercent == 96)
        #expect(l.models == [.init(name: "Fable", window: LimitWindow(usedPercent: 78, resetsAt: l.sevenDay?.resetsAt))])
        var cal = Calendar(identifier: .gregorian); cal.timeZone = ist
        let r = try #require(l.fiveHour?.resetsAt)
        #expect(cal.dateComponents([.year, .month, .day, .hour, .minute], from: r)
                == DateComponents(year: 2026, month: 11, day: 17, hour: 5, minute: 19))
        let w = try #require(l.sevenDay?.resetsAt)
        #expect(cal.component(.hour, from: w) == 16 && cal.component(.minute, from: w) == 59)
    }

    @Test func handlesMissingResetAndOtherFormats() throws {
        let l = try #require(ClaudeUsageFetcher.parse("Current session: 4.5% used\nCurrent week (all models): 100% used · resets 9pm", now: now))
        #expect(l.fiveHour == LimitWindow(usedPercent: 4.5, resetsAt: nil))
        #expect(l.sevenDay?.usedPercent == 100)
        #expect(l.sevenDay?.resetsAt != nil)
    }

    @Test func yearRollsOver() throws {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 30
        let dec30 = Calendar(identifier: .gregorian).date(from: c)!
        let d = try #require(ClaudeUsageFetcher.parseReset("Jan 2 at 5am", timeZone: "UTC", now: dec30))
        #expect(Calendar(identifier: .gregorian).component(.year, from: d) == 2027)
    }

    @Test func notUsageTextIsNil() {
        #expect(ClaudeUsageFetcher.parse("Error: not logged in") == nil)
    }
}

@MainActor @Suite struct KeepAwakeTests {
    final class FakePower {
        var held: [IOPMAssertionID: Bool] = [:]   // id → is it the display
        var next: IOPMAssertionID = 1
        lazy var power = KeepAwake.Power(
            create: { _, display in let id = self.next; self.next += 1; self.held[id] = display; return id },
            release: { id in self.held[id] = nil })
    }

    func make(_ fake: FakePower, defaults: UserDefaults? = nil) -> KeepAwake {
        KeepAwake(power: fake.power, defaults: defaults, keepDisplayOn: true)
    }

    @Test func timedHoldExpiresAndReleases() {
        let fake = FakePower(), ka = make(fake)
        var expired = false
        ka.onExpire = { expired = true }
        let t0 = Date()
        ka.start(3600, now: t0)
        #expect(Array(fake.held.values) == [true])
        #expect(ka.statusText(now: t0.addingTimeInterval(60)) == "59 min left")
        #expect(ka.statusText(now: t0.addingTimeInterval(-3 * 3600 + 3600)) == "3 h left")
        ka.checkExpiry(now: t0.addingTimeInterval(1800))
        #expect(ka.isActive)
        ka.checkExpiry(now: t0.addingTimeInterval(3601))
        #expect(!ka.isActive && expired && fake.held.isEmpty)
    }

    @Test func switchingDisplayReplacesAssertion() {
        let fake = FakePower(), ka = make(fake)
        ka.start(nil)
        ka.keepDisplayOn = false
        #expect(Array(fake.held.values) == [false])   // the old one was released, only system sleep is prevented
        ka.stop()
        #expect(fake.held.isEmpty)
    }

    @Test func holdsOnlyWhileAgentsWorkWhenEnabled() {
        let fake = FakePower(), ka = make(fake)
        ka.agentsWorking = true
        #expect(fake.held.isEmpty)                      // the option is off
        ka.whileAgentsWork = true
        #expect(fake.held.count == 1)
        #expect(ka.statusText() == "agent working")
        ka.agentsWorking = false
        #expect(fake.held.isEmpty)
    }

    @Test func restoresUnfinishedDuration() throws {
        let d = MemoryDefaults()
        let fake = FakePower()
        let started = Date().addingTimeInterval(-600)
        make(fake, defaults: d).start(3 * 3600, now: started)
        let again = make(FakePower(), defaults: d)
        again.restore()
        #expect(again.isActive)
        #expect((again.remaining() ?? 0) > 2.7 * 3600)
    }

    @Test func realAssertionCanBeTakenAndReleased() throws {
        let id = try #require(KeepAwake.Power.system.create("Bud test", false))
        KeepAwake.Power.system.release(id)
    }
}

@Suite struct LanguageTests {
    @Test func englishIsTheDefault() {
        #expect(Language.current == .english)
        #expect(L("Settings", "Ayarlar") == "Settings")
        #expect(percentText(41.6) == "42%")
    }
}
