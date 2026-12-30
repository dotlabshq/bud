import Foundation

enum SessionState: String, Codable {
    case idle, working, waiting, done, error
}

struct AgentSession: Codable, Identifiable {
    let id: String              // "source:session"
    let source: AgentSource
    var project: String
    var cwd: String?
    var state: SessionState
    var message: String?
    var updatedAt: Date
    var termProgram: String?
    /// Set when a turn starts (goes to working); kept even if a wait comes in between.
    var workingSince: Date?
    /// Length of the last finished turn, in seconds.
    var lastTurnDuration: TimeInterval?
}

/// Tracks all agent sessions and reports changes.
@MainActor
final class SessionStore {
    private(set) var sessions: [String: AgentSession] = [:]

    /// (incoming event, current session list)
    var onChange: ((AgentEvent?, [AgentSession]) -> Void)?

    private var sweepTimer: Timer?

    /// How long the same state from the same session counts as a repeat, in seconds.
    static let duplicateWindow: TimeInterval = 15

    init() {
        sweepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        }
    }

    var sorted: [AgentSession] {
        sessions.values.sorted { a, b in
            if a.state.priority != b.state.priority { return a.state.priority > b.state.priority }
            return a.updatedAt > b.updatedAt
        }
    }

    func apply(_ e: AgentEvent) {
        let key = "\(e.source.rawValue):\(e.sessionId)"

        if e.kind == .sessionEnd {
            // The hook and the session watcher may both report the same close
            let existed = sessions.removeValue(forKey: key) != nil
            onChange?(existed ? e : nil, sorted)
            return
        }

        let previous = sessions[key]
        // When a turn ends with an error the watcher also says "done"; do not cover the error with a ✓
        if let previous, e.source == .claude, e.kind == .done, previous.state == .error,
           Date().timeIntervalSince(previous.updatedAt) < Self.duplicateWindow { return }
        var s = previous ?? AgentSession(id: key, source: e.source, project: e.project, cwd: e.cwd,
                                               state: .idle, message: nil, updatedAt: Date(),
                                               termProgram: e.termProgram)
        s.project = e.project
        s.cwd = e.cwd ?? s.cwd
        s.updatedAt = Date()
        s.termProgram = e.termProgram ?? s.termProgram
        switch e.kind {
        case .working:
            if s.workingSince == nil { s.workingSince = Date() }
        case .waiting:
            break // waiting for permission or an answer does not end the turn
        case .done, .error:
            if let since = s.workingSince {
                s.lastTurnDuration = Date().timeIntervalSince(since)
            } else if previous?.state != (e.kind == .done ? .done : .error) {
                s.lastTurnDuration = nil // we did not see the turn start (e.g. the app was opened mid-turn)
            } // otherwise it is a second report of the same finish: keep the duration
            s.workingSince = nil
        default:
            s.workingSince = nil
        }
        switch e.kind {
        case .sessionStart: s.state = .idle; s.message = nil
        case .working: s.state = .working; s.message = nil
        case .waiting: s.state = .waiting; s.message = e.message
        case .done: s.state = .done; s.message = e.message
        case .error: s.state = .error; s.message = e.message
        case .info: s.state = .done; s.message = e.message
        case .idle: s.state = .idle; s.message = nil
        case .sessionEnd: break
        }
        sessions[key] = s
        // A Claude session can be reported both by the hook and by its ~/.claude/sessions record.
        // If the same state arrives again within seconds, do not repeat the sound and text.
        if let previous, e.source == .claude, previous.state == s.state,
           s.updatedAt.timeIntervalSince(previous.updatedAt) < Self.duplicateWindow {
            if s.message == nil { s.message = previous.message; sessions[key] = s }
            onChange?(nil, sorted)
            return
        }
        onChange?(e, sorted)
    }

    /// Marks one session as seen (a waiting session stays waiting).
    func acknowledge(_ id: String) -> AgentSession? {
        guard let s = sessions[id] else { return nil }
        if s.state == .done || s.state == .error {
            sessions[id]?.state = .idle
            sessions[id]?.message = nil
            onChange?(nil, sorted)
        }
        return s
    }

    /// When the user clicks the drop, returns the most urgent session and marks it as seen.
    func acknowledgeMostUrgent() -> AgentSession? {
        guard let top = sorted.first(where: { $0.state == .waiting || $0.state == .done || $0.state == .error })
        else { return nil }
        if top.state != .waiting { // a waiting session stays waiting until its agent works again
            sessions[top.id]?.state = .idle
            sessions[top.id]?.message = nil
            onChange?(nil, sorted)
        }
        return top
    }

    /// Tidies up sessions that have been silent for a long time.
    private func sweep() {
        let now = Date()
        var changed = false
        for (k, s) in sessions {
            let age = now.timeIntervalSince(s.updatedAt)
            if s.state == .working && age > 20 * 60 { sessions[k]?.state = .idle; changed = true }
            if age > 6 * 60 * 60 { sessions.removeValue(forKey: k); changed = true }
        }
        if changed { onChange?(nil, sorted) }
    }
}

extension SessionState {
    var priority: Int {
        switch self {
        case .waiting: return 4
        case .error: return 3
        case .done: return 2
        case .working: return 1
        case .idle: return 0
        }
    }

    var label: String {
        switch self {
        case .waiting: return L("waiting for you", "seni bekliyor")
        case .error: return L("failed", "hata verdi")
        case .done: return L("done", "bitti")
        case .working: return L("working", "çalışıyor")
        case .idle: return L("idle", "boşta")
        }
    }
}
