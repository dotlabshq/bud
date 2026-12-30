import Foundation

enum SessionState: String, Codable {
    case idle, working, waiting, done, error
}

struct AgentSession: Codable, Identifiable {
    let id: String              // "kaynak:oturum"
    let source: AgentSource
    var project: String
    var cwd: String?
    var state: SessionState
    var message: String?
    var updatedAt: Date
    var termProgram: String?
    /// Tur başladığında (çalışmaya geçince) ayarlanır; bekleme araya girse de korunur.
    var workingSince: Date?
    /// Son biten turun süresi (sn).
    var lastTurnDuration: TimeInterval?
}

/// Tüm agent oturumlarını takip eder ve değişince haber verir.
@MainActor
final class SessionStore {
    private(set) var sessions: [String: AgentSession] = [:]

    /// (gelen olay, güncel oturum listesi)
    var onChange: ((AgentEvent?, [AgentSession]) -> Void)?

    private var sweepTimer: Timer?

    /// Aynı oturumdan aynı durumun tekrar sayılacağı süre (sn).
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
            // Hook ve kayıt izleyici aynı kapanışı iki kez bildirebilir
            let existed = sessions.removeValue(forKey: key) != nil
            onChange?(existed ? e : nil, sorted)
            return
        }

        let previous = sessions[key]
        // Tur hatayla bitince kayıt izleyici de "bitti" der; hatayı ✓ ile ezme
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
            break // izin / yanıt beklemek turu bitirmez
        case .done, .error:
            if let since = s.workingSince {
                s.lastTurnDuration = Date().timeIntervalSince(since)
            } else if previous?.state != (e.kind == .done ? .done : .error) {
                s.lastTurnDuration = nil // turun başını görmedik (ör. uygulama tur ortasında açıldı)
            } // aksi halde aynı bitişin ikinci bildirimi: süreyi koru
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
        // Claude oturumu hem hook'tan hem ~/.claude/sessions kaydından bildirilebilir.
        // Aynı durum birkaç saniye içinde ikinci kez gelirse sesi ve yazıyı tekrarlama.
        if let previous, e.source == .claude, previous.state == s.state,
           s.updatedAt.timeIntervalSince(previous.updatedAt) < Self.duplicateWindow {
            if s.message == nil { s.message = previous.message; sessions[key] = s }
            onChange?(nil, sorted)
            return
        }
        onChange?(e, sorted)
    }

    /// Belirli bir oturumu "görüldü" yapar (bekleyen oturum bekler durumda kalır).
    func acknowledge(_ id: String) -> AgentSession? {
        guard let s = sessions[id] else { return nil }
        if s.state == .done || s.state == .error {
            sessions[id]?.state = .idle
            sessions[id]?.message = nil
            onChange?(nil, sorted)
        }
        return s
    }

    /// Kullanıcı damlaya tıklayınca en acil oturumu döndürür ve "görüldü" yapar.
    func acknowledgeMostUrgent() -> AgentSession? {
        guard let top = sorted.first(where: { $0.state == .waiting || $0.state == .done || $0.state == .error })
        else { return nil }
        if top.state != .waiting { // bekleyen oturum, agent tekrar çalışana kadar bekler durumda kalır
            sessions[top.id]?.state = .idle
            sessions[top.id]?.message = nil
            onChange?(nil, sorted)
        }
        return top
    }

    /// Uzun süredir ses gelmeyen oturumları sadeleştirir.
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
        case .waiting: return "seni bekliyor"
        case .error: return "hata verdi"
        case .done: return "bitti"
        case .working: return "çalışıyor"
        case .idle: return "boşta"
        }
    }
}
