import Foundation

/// Hangi araçtan geldiği.
enum AgentSource: String, Codable {
    case claude, codex, custom

    var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .custom: return "Özel"
        }
    }
}

/// Uygulamanın anladığı sade olay türleri.
enum AgentEventKind: String, Codable {
    case sessionStart   // oturum açıldı
    case working        // agent çalışıyor
    case waiting        // izin ya da yanıt bekliyor
    case done           // tur bitti
    case error          // hata
    case sessionEnd     // oturum kapandı
    case idle           // boşa düştü (ör. bekleme iptal edildi); uyarı yok
    case info           // sadece bilgi (CI, test vb. özel bildirimler)
}

struct AgentEvent {
    var source: AgentSource
    var kind: AgentEventKind
    var sessionId: String
    var cwd: String?
    var message: String?
    var termProgram: String?
    var title: String?

    var project: String {
        if let title, !title.isEmpty { return title }
        guard let cwd, !cwd.isEmpty else { return source.displayName }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }
}

/// Agent mesajlarını damlaya sığacak kısa bir cümleye indirir.
enum MessageSummary {
    /// Markdown işaretlerini atar, ilk anlamlı cümleyi alır, `limit` karakterde keser.
    static func short(_ text: String?, limit: Int = 90) -> String? {
        guard let text else { return nil }
        var lines: [String] = [], headings: [String] = []
        var inCode = false
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode || line.isEmpty || line.hasPrefix("|") || line.allSatisfy({ "-=*_ ".contains($0) }) { continue }
            // Başlıklar ("## Özet") bilgi taşımaz; yalnızca başka metin yoksa kullanılır
            let isHeading = line.hasPrefix("#")
            // Başlık, madde, alıntı işaretleri
            while let f = line.first, "#>*-+".contains(f) { line.removeFirst(); line = line.trimmingCharacters(in: .whitespaces) }
            if let r = line.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) { line.removeSubrange(r) }
            // [metin](bağlantı) → metin, **kalın** / `kod` → düz
            line = line.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\*{1,3}|`+|__"#, with: "", options: .regularExpression)
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { if isHeading { headings.append(line) } else { lines.append(line) } }
        }
        if lines.isEmpty { lines = headings }
        guard let first = lines.first else { return nil }
        // İlk cümle; çok kısaysa (ör. "Tamam.") bir sonrakini de ekle
        var sentence = firstSentence(first)
        if sentence.count < 25, let last = sentence.last, ".!?".contains(last), lines.count > 1 {
            sentence += " " + firstSentence(lines[1])
        }
        if sentence.count > limit {
            let cut = sentence.prefix(limit - 1)
            let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
            sentence = atWord.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:")) + "…"
        }
        return sentence
    }

    private static func firstSentence(_ line: String) -> String {
        if let r = line.range(of: #"[.!?](\s|$)"#, options: .regularExpression) {
            return String(line[..<r.lowerBound]) + String(line[r.lowerBound])
        }
        return line
    }

    /// "45 sn", "4 dk", "1 sa 5 dk"; 10 saniyeden kısa turlar için nil.
    static func duration(_ seconds: TimeInterval?) -> String? {
        guard let s = seconds, s >= 10 else { return nil }
        if s < 60 { return "\(Int(s)) sn" }
        let m = Int((s / 60).rounded())
        if m < 60 { return "\(m) dk" }
        return m % 60 == 0 ? "\(m / 60) sa" : "\(m / 60) sa \(m % 60) dk"
    }
}

/// Hook'lardan gelen ham JSON'u AgentEvent'e çevirir.
/// Bu kısım saf Foundation; birim testi yazmak kolay.
enum AgentEventParser {
    struct Meta {
        var cwd: String?
        var termProgram: String?
    }

    static func parse(source: AgentSource, body: Data, meta: Meta) -> AgentEvent? {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        switch source {
        case .claude: return parseClaude(json, meta: meta)
        case .codex: return parseCodex(json, meta: meta)
        case .custom: return parseCustom(json, meta: meta)
        }
    }

    /// Claude Code hook girdisi: session_id, cwd, hook_event_name, (Notification için) message ...
    static func parseClaude(_ j: [String: Any], meta: Meta) -> AgentEvent? {
        guard let name = j["hook_event_name"] as? String else { return nil }
        let kind: AgentEventKind
        switch name {
        case "SessionStart": kind = .sessionStart
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "SubagentStop", "PreCompact": kind = .working
        case "Notification": kind = .waiting
        case "Stop": kind = .done
        case "StopFailure": kind = .error       // tur bir API hatasıyla bitti
        case "SessionEnd": kind = .sessionEnd
        default: return nil
        }
        let sessionId = (j["session_id"] as? String) ?? meta.cwd ?? "claude"
        // Notification → "message"; Stop → "last_assistant_message" (Claude'un turdaki son cevabı)
        var message = (j["message"] as? String) ?? (j["last_assistant_message"] as? String)
        if let m = message, m.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { message = nil }
        if kind == .error { message = failureText(j["error"] as? String) ?? message }
        if kind == .waiting, message == nil { message = "Seni bekliyor" }
        return AgentEvent(source: .claude, kind: kind, sessionId: sessionId,
                          cwd: (j["cwd"] as? String) ?? meta.cwd, message: message,
                          termProgram: meta.termProgram)
    }

    private static func failureText(_ code: String?) -> String? {
        switch code {
        case "rate_limit": return "Kullanım limiti doldu"
        case "authentication_failed": return "Yeniden oturum açman gerekiyor"
        case "billing_error": return "Ödeme sorunu"
        case "server_error": return "Claude sunucusu yanıt vermiyor"
        case "max_output_tokens": return "Yanıt çok uzun, yarıda kaldı"
        default: return nil
        }
    }

    /// Codex `notify` girdisi: {"type":"agent-turn-complete", "last-assistant-message": ..., ...}
    static func parseCodex(_ j: [String: Any], meta: Meta) -> AgentEvent? {
        let type = (j["type"] as? String) ?? "agent-turn-complete"
        let kind: AgentEventKind
        switch type {
        case "agent-turn-complete": kind = .done
        case let t where t.contains("approval") || t.contains("input"): kind = .waiting
        case let t where t.contains("error"): kind = .error
        default: kind = .info
        }
        let sessionId = (j["thread-id"] as? String) ?? (j["session-id"] as? String)
            ?? (j["cwd"] as? String) ?? meta.cwd ?? "codex"
        let last = (j["last-assistant-message"] as? String).map { String($0.prefix(140)) }
        return AgentEvent(source: .codex, kind: kind, sessionId: sessionId,
                          cwd: (j["cwd"] as? String) ?? meta.cwd, message: last,
                          termProgram: meta.termProgram)
    }

    /// Kendi betikleriniz için: {"kind":"done","title":"CI","message":"Derleme geçti","id":"ci"}
    static func parseCustom(_ j: [String: Any], meta: Meta) -> AgentEvent? {
        let kind = AgentEventKind(rawValue: (j["kind"] as? String) ?? "info") ?? .info
        return AgentEvent(source: .custom, kind: kind,
                          sessionId: (j["id"] as? String) ?? (j["title"] as? String) ?? "custom",
                          cwd: meta.cwd, message: j["message"] as? String,
                          termProgram: meta.termProgram,
                          title: j["title"] as? String)
    }
}
