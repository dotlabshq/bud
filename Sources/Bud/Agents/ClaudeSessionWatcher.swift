import Foundation

/// The `~/.claude/sessions/<pid>.json` record Claude Code keeps for every open session.
/// Works without hooks and also sees sessions that were already open when the app started.
struct ClaudeLiveSession: Equatable {
    var pid: Int32
    var sessionId: String
    var cwd: String?
    var status: String          // busy | idle | waiting
    var waitingFor: String?     // e.g. "input needed"
    var name: String?           // session title
    var entrypoint: String?     // e.g. "claude-desktop"

    var state: SessionState {
        switch status {
        case "busy": return .working
        case "waiting": return .waiting
        default: return .idle
        }
    }

    static func parse(_ data: Data) -> ClaudeLiveSession? {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sessionId = j["sessionId"] as? String, !sessionId.isEmpty,
              let pid = (j["pid"] as? NSNumber)?.int32Value else { return nil }
        let nonEmpty: (Any?) -> String? = { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return ClaudeLiveSession(pid: pid, sessionId: sessionId, cwd: nonEmpty(j["cwd"]),
                                 status: (j["status"] as? String) ?? "idle",
                                 waitingFor: nonEmpty(j["waitingFor"]), name: nonEmpty(j["name"]),
                                 entrypoint: nonEmpty(j["entrypoint"]))
    }

    /// What the session is waiting for, as shown in the drop and in notifications.
    var waitingMessage: String {
        let reason: String
        switch waitingFor?.lowercased() {
        case nil: reason = L("Waiting for you", "Seni bekliyor")
        case "input needed": reason = L("Needs your answer", "Yanıtını bekliyor")
        case let w? where w.contains("permission"): reason = L("Needs permission", "İzin bekliyor")
        case let w?: reason = w
        }
        guard let name else { return reason }
        return "\(name) · \(reason)"
    }

    func event(_ kind: AgentEventKind, message: String? = nil) -> AgentEvent {
        AgentEvent(source: .claude, kind: kind, sessionId: sessionId, cwd: cwd, message: message,
                   termProgram: entrypoint == "claude-desktop" ? entrypoint : nil)
    }
}

/// Produces events from the difference between two scans. Pure logic, easy to unit test.
enum ClaudeSessionDiff {
    static func events(old: [String: ClaudeLiveSession], new: [String: ClaudeLiveSession]) -> [AgentEvent] {
        var out: [AgentEvent] = []
        for (id, s) in new.sorted(by: { $0.key < $1.key }) {
            guard let prev = old[id] else {
                // First time this session is seen (including ones already open at launch)
                switch s.state {
                case .working: out.append(s.event(.working))
                case .waiting: out.append(s.event(.waiting, message: s.waitingMessage))
                default: out.append(s.event(.idle))
                }
                continue
            }
            if prev.state == s.state {
                if s.state == .waiting && prev.waitingFor != s.waitingFor {
                    out.append(s.event(.waiting, message: s.waitingMessage))
                }
                continue
            }
            switch (prev.state, s.state) {
            case (_, .working): out.append(s.event(.working))
            case (_, .waiting): out.append(s.event(.waiting, message: s.waitingMessage))
            case (.working, _): out.append(s.event(.done))                   // turn finished
            default: out.append(s.event(.idle))                              // the wait was cancelled
            }
        }
        for (id, s) in old where new[id] == nil {
            out.append(s.event(.sessionEnd))
        }
        return out
    }
}

/// Scans `~/.claude/sessions` at short intervals. The files are few and small, so scanning is cheap.
@MainActor
final class ClaudeSessionWatcher {
    private let dir: URL
    private let interval: TimeInterval
    private var timer: Timer?
    private var known: [String: ClaudeLiveSession] = [:]
    private let onEvent: (AgentEvent) -> Void

    init(dir: URL = AppPaths.claudeSessionsDir, interval: TimeInterval = 1.5, onEvent: @escaping (AgentEvent) -> Void) {
        self.dir = dir
        self.interval = interval
        self.onEvent = onEvent
    }

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        scan()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        t.tolerance = interval * 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Stopping removes the tracked sessions from the list.
    func stop() {
        timer?.invalidate()
        timer = nil
        ClaudeSessionDiff.events(old: known, new: [:]).forEach(onEvent)
        known = [:]
    }

    private func scan() {
        let current = Self.readSessions(in: dir)
        let events = ClaudeSessionDiff.events(old: known, new: current)
        known = current
        events.forEach(onEvent)
    }

    nonisolated static func readSessions(in dir: URL) -> [String: ClaudeLiveSession] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var out: [String: ClaudeLiveSession] = [:]
        for f in files where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f), let s = ClaudeLiveSession.parse(data),
                  isAlive(s.pid) else { continue }
            // Bud's own `claude -p /usage` call (its working directory is ~/.bud)
            if let cwd = s.cwd, URL(fileURLWithPath: cwd).standardizedFileURL.path == AppPaths.supportDir.standardizedFileURL.path { continue }
            // If a session has several records (after a restart), the last one wins
            out[s.sessionId] = s
        }
        return out
    }

    /// Ignore the record if the process is gone (crashed sessions can leave their file behind).
    nonisolated static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }
}
