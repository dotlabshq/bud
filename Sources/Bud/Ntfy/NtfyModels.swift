import Foundation

/// Bir ntfy konusuna abonelik. Erişim anahtarı burada değil, Anahtar Zinciri'nde durur.
struct NtfySubscription: Codable, Equatable, Identifiable {
    var id: String = UUID().uuidString
    var server: String              // "https://ntfy.sh"
    var topic: String
    var name: String?               // menüde ve damlada görünen ad
    var muted = false
    var hasToken = false
    /// Alınan son mesajın zamanı (unix sn). Yeniden bağlanınca kaçan mesajlar buradan istenir.
    var lastTime: Int
    /// Aynı saniyedeki mesajlar tekrar gelebildiği için son görülen kimlikler.
    var recentIds: [String] = []

    var displayName: String { name ?? topic }

    var streamURL: URL? { URL(string: "\(server)/\(topic)/json?since=\(lastTime)") }

    /// Mesajı görüldü olarak işler; daha önce görülmüşse `false`.
    mutating func markSeen(_ m: NtfyMessage) -> Bool {
        guard !recentIds.contains(m.id) else { return false }
        recentIds = Array((recentIds + [m.id]).suffix(50))
        lastTime = max(lastTime, m.time)
        return true
    }
}

/// Kullanıcının yazdığı sunucu ve konuyu doğrular.
enum NtfyAddress {
    static let defaultServer = "https://ntfy.sh"

    enum Invalid: Error, LocalizedError, Equatable {
        case topic, server, insecure
        var errorDescription: String? {
            switch self {
            case .topic: return "Konu adı en fazla 64 karakter olabilir; harf, rakam, - ve _ içerebilir."
            case .server: return "Sunucu adresi anlaşılamadı. Örnek: https://ntfy.sh"
            case .insecure: return "İnternetteki sunucular için https gerekli. http yalnızca yerel ağda kullanılabilir."
            }
        }
    }

    /// Konu alanına tam adres de yapıştırılabilir: "https://ntfy.sh/konu", "ntfy.sh/konu", "ntfy://sunucu/konu".
    static func parse(server: String, topic: String) throws -> (server: String, topic: String) {
        var server = server.trimmingCharacters(in: .whitespacesAndNewlines)
        var topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        while topic.hasSuffix("/") { topic.removeLast() }
        if let slash = topic.lastIndex(of: "/") {
            server = String(topic[..<slash])
            topic = String(topic[topic.index(after: slash)...])
        }
        guard topic.range(of: #"^[-_A-Za-z0-9]{1,64}$"#, options: .regularExpression) != nil else { throw Invalid.topic }

        if server.isEmpty { server = defaultServer }
        if server.lowercased().hasPrefix("ntfy://") { server = "https://" + server.dropFirst("ntfy://".count) }
        if !server.contains("://") { server = "https://" + server }
        while server.hasSuffix("/") { server.removeLast() }
        guard let c = URLComponents(string: server), let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else {
            throw Invalid.server
        }
        if scheme == "http" && !isLocal(host: host) { throw Invalid.insecure }
        return (server, topic)
    }

    /// localhost, noktasız ad, .local ya da özel / Tailscale IPv4 aralığı.
    static func isLocal(host: String) -> Bool {
        let h = host.lowercased()
        let parts = h.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        if parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil {
            return a == 127 || a == 10 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b))
                || (a == 100 && (64...127).contains(b))
        }
        return h == "localhost" || h.hasSuffix(".local") || !(h.contains(".") || h.contains(":"))
    }
}

struct NtfyMessage: Equatable {
    var id: String
    var time: Int
    var title: String?
    var message: String
    var priority: Int               // 1 (en düşük) – 5 (en yüksek)
    var tags: [String]
    var click: URL?

    /// Emoji karşılığı olan ilk etiket.
    var emoji: String? { tags.lazy.compactMap { Self.emojis[$0] }.first }

    private static let emojis = [
        "warning": "⚠️", "rotating_light": "🚨", "white_check_mark": "✅", "heavy_check_mark": "✔️", "x": "❌",
        "tada": "🎉", "skull": "💀", "fire": "🔥", "rocket": "🚀", "bell": "🔔", "loudspeaker": "📢",
        "computer": "💻", "bug": "🐛", "lock": "🔒", "package": "📦", "moneybag": "💰", "+1": "👍", "-1": "👎",
    ]
}

/// Akıştaki bir satır.
enum NtfyEvent: Equatable {
    case open
    case message(NtfyMessage)
    case other                      // keepalive vb.

    /// ntfy satırı değilse `nil`.
    static func parse(_ line: String) -> NtfyEvent? {
        guard let j = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let event = j["event"] as? String else { return nil }
        switch event {
        case "open": return .open
        case "message":
            guard let id = j["id"] as? String, let time = (j["time"] as? NSNumber)?.intValue else { return .other }
            let title = (j["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let priority = (j["priority"] as? NSNumber)?.intValue ?? 3
            // Bağlantıyı herkes gönderebilir; yalnızca web adreslerini kabul et
            let click = (j["click"] as? String).flatMap(URL.init(string:))
                .flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
            return .message(NtfyMessage(id: id, time: time, title: title, message: j["message"] as? String ?? "",
                                        priority: min(max(priority, 1), 5), tags: j["tags"] as? [String] ?? [], click: click))
        default: return .other
        }
    }
}
