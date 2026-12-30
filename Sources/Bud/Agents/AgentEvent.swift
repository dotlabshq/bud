import Foundation

/// Which tool it came from.
enum AgentSource: String, Codable {
    case claude, codex, custom

    var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .custom: return L("Custom", "Özel")
        }
    }
}

/// The simple event kinds the app understands.
enum AgentEventKind: String, Codable {
    case sessionStart   // session opened
    case working        // agent is working
    case waiting        // waiting for permission or an answer
    case done           // turn finished
    case error          // error
    case sessionEnd     // session closed
    case idle           // went idle (e.g. the wait was cancelled); no alert
    case info           // just information (CI, tests and other custom notifications)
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

/// Reduces agent messages to a short sentence that fits in the drop.
enum MessageSummary {
    /// Strips Markdown, takes the first meaningful sentence and cuts it at `limit` characters.
    static func short(_ text: String?, limit: Int = 90) -> String? {
        guard let text else { return nil }
        var lines: [String] = [], headings: [String] = []
        var inCode = false
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode || line.isEmpty || line.hasPrefix("|") || line.allSatisfy({ "-=*_ ".contains($0) }) { continue }
            // Headings ("## Summary") carry no information; used only when there is no other text
            let isHeading = line.hasPrefix("#")
            // Heading, list and quote markers
            while let f = line.first, "#>*-+".contains(f) { line.removeFirst(); line = line.trimmingCharacters(in: .whitespaces) }
            if let r = line.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) { line.removeSubrange(r) }
            // [text](link) → text, **bold** / `code` → plain
            line = line.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\*{1,3}|`+|__"#, with: "", options: .regularExpression)
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { if isHeading { headings.append(line) } else { lines.append(line) } }
        }
        if lines.isEmpty { lines = headings }
        guard let first = lines.first else { return nil }
        // First sentence; if it is very short (e.g. "Done."), add the next one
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

    /// "45 s", "4 min", "1 h 5 min"; nil for turns shorter than 10 seconds.
    static func duration(_ seconds: TimeInterval?) -> String? {
        guard let s = seconds, s >= 10 else { return nil }
        if s < 60 { return L("\(Int(s)) s", "\(Int(s)) sn") }
        let m = Int((s / 60).rounded())
        if m < 60 { return L("\(m) min", "\(m) dk") }
        return m % 60 == 0 ? L("\(m / 60) h", "\(m / 60) sa") : L("\(m / 60) h \(m % 60) min", "\(m / 60) sa \(m % 60) dk")
    }
}

/// Turns raw hook JSON into an AgentEvent.
/// Pure Foundation, so it is easy to unit test.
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

    /// Claude Code hook input: session_id, cwd, hook_event_name, message (for Notification) ...
    static func parseClaude(_ j: [String: Any], meta: Meta) -> AgentEvent? {
        guard let name = j["hook_event_name"] as? String else { return nil }
        let kind: AgentEventKind
        switch name {
        case "SessionStart": kind = .sessionStart
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "SubagentStop", "PreCompact": kind = .working
        case "Notification": kind = .waiting
        case "Stop": kind = .done
        case "StopFailure": kind = .error       // the turn ended with an API error
        case "SessionEnd": kind = .sessionEnd
        default: return nil
        }
        let sessionId = (j["session_id"] as? String) ?? meta.cwd ?? "claude"
        // Notification → "message"; Stop → "last_assistant_message" (Claude's last reply in the turn)
        var message = (j["message"] as? String) ?? (j["last_assistant_message"] as? String)
        if let m = message, m.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { message = nil }
        if kind == .error { message = failureText(j["error"] as? String) ?? message }
        if kind == .waiting, message == nil { message = L("Waiting for you", "Seni bekliyor") }
        return AgentEvent(source: .claude, kind: kind, sessionId: sessionId,
                          cwd: (j["cwd"] as? String) ?? meta.cwd, message: message,
                          termProgram: meta.termProgram)
    }

    private static func failureText(_ code: String?) -> String? {
        switch code {
        case "rate_limit": return L("Usage limit reached", "Kullanım limiti doldu")
        case "authentication_failed": return L("You need to sign in again", "Yeniden oturum açman gerekiyor")
        case "billing_error": return L("Billing problem", "Ödeme sorunu")
        case "server_error": return L("Claude is not responding", "Claude sunucusu yanıt vermiyor")
        case "max_output_tokens": return L("The answer was too long and was cut off", "Yanıt çok uzun, yarıda kaldı")
        default: return nil
        }
    }

    /// Codex `notify` input: {"type":"agent-turn-complete", "last-assistant-message": ..., ...}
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

    /// For your own scripts: {"kind":"done","title":"CI","message":"Build passed","id":"ci"}
    static func parseCustom(_ j: [String: Any], meta: Meta) -> AgentEvent? {
        let kind = AgentEventKind(rawValue: (j["kind"] as? String) ?? "info") ?? .info
        return AgentEvent(source: .custom, kind: kind,
                          sessionId: (j["id"] as? String) ?? (j["title"] as? String) ?? "custom",
                          cwd: meta.cwd, message: j["message"] as? String,
                          termProgram: meta.termProgram,
                          title: j["title"] as? String)
    }
}
