import Foundation

/// Claude abonelik kullanım limitleri (5 saatlik ve haftalık pencere).
/// Kaynak: Claude Code'un statusline betiğine verdiği JSON'daki `rate_limits` alanı.
/// Bu alan yalnızca abonelikte ve oturum ilk API yanıtını aldıktan sonra gelir.
struct LimitWindow: Equatable {
    var usedPercent: Double
    var resetsAt: Date?
}

struct ClaudeLimits: Equatable {
    var fiveHour: LimitWindow?
    var sevenDay: LimitWindow?
    var model: String?
    /// Modele özel haftalık pencereler (ör. "Fable" %78); yalnızca menüde gösterilir.
    var models: [NamedWindow] = []

    struct NamedWindow: Equatable {
        var name: String
        var window: LimitWindow
    }

    enum Window: String, CaseIterable {
        case fiveHour, sevenDay
        var label: String { self == .fiveHour ? "5 saatlik limit" : "Haftalık limit" }
        var shortLabel: String { self == .fiveHour ? "5s" : "hafta" }
    }

    subscript(w: Window) -> LimitWindow? { w == .fiveHour ? fiveHour : sevenDay }

    var isEmpty: Bool { fiveHour == nil && sevenDay == nil }

    /// Statusline JSON'unu okur. `rate_limits` yoksa limitler boş döner (model adı yine de alınır).
    static func parse(statusline data: Data) -> ClaudeLimits? {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let model = (j["model"] as? [String: Any])?["display_name"] as? String
        let rl = j["rate_limits"] as? [String: Any]
        return ClaudeLimits(fiveHour: window(rl?["five_hour"]), sevenDay: window(rl?["seven_day"]), model: model)
    }

    private static func window(_ any: Any?) -> LimitWindow? {
        guard let w = any as? [String: Any], let pct = (w["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
        var reset: Date?
        if let n = w["resets_at"] as? NSNumber {
            reset = Date(timeIntervalSince1970: n.doubleValue)
        } else if let s = w["resets_at"] as? String {
            reset = ISO8601DateFormatter.withFractions.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        }
        return LimitWindow(usedPercent: max(0, pct), resetsAt: reset)
    }

    /// Statusline'da gösterilen kısa satır: "Opus 5.5 · 5s %23 · hafta %95"
    var statusLine: String {
        var parts: [String] = []
        if let model { parts.append(model) }
        for w in Window.allCases {
            if let v = self[w] { parts.append("\(w.shortLabel) %\(Int(v.usedPercent.rounded()))") }
        }
        return parts.joined(separator: " · ")
    }

    /// "Çar 17:00" / "05:20" — 24 saatten yakınsa yalnızca saat.
    static func resetText(_ date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "tr_TR")
        f.dateFormat = date.timeIntervalSince(now) < 20 * 3600 ? "HH:mm" : "EEE HH:mm"
        return f.string(from: date)
    }
}

extension ISO8601DateFormatter {
    static let withFractions: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

/// Bir pencere eşiklerden birini (80, 90, 100) yukarı doğru geçince bir kez uyarı üretir.
/// Pencere sıfırlanınca (resetsAt değişince ya da yüzde düşünce) sayaç baştan başlar.
struct LimitAlertTracker {
    static let thresholds: [Double] = [80, 90, 100]

    struct Alert: Equatable {
        var window: ClaudeLimits.Window
        var threshold: Double
        var usedPercent: Double
        var resetsAt: Date?
    }

    private var level: [ClaudeLimits.Window: Double] = [:]
    private var period: [ClaudeLimits.Window: Date] = [:]
    private var lastPercent: [ClaudeLimits.Window: Double] = [:]

    mutating func check(_ limits: ClaudeLimits) -> [Alert] {
        var out: [Alert] = []
        for w in ClaudeLimits.Window.allCases {
            guard let v = limits[w] else { continue }
            let newPeriod = v.resetsAt.map { r in period[w].map { abs($0.timeIntervalSince(r)) > 60 } ?? false } ?? false
            if newPeriod || v.usedPercent + 5 < (lastPercent[w] ?? 0) { level[w] = 0 }
            if let r = v.resetsAt { period[w] = r }
            lastPercent[w] = v.usedPercent
            guard let crossed = Self.thresholds.last(where: { v.usedPercent >= $0 }), crossed > (level[w] ?? 0) else { continue }
            level[w] = crossed
            out.append(Alert(window: w, threshold: crossed, usedPercent: v.usedPercent, resetsAt: v.resetsAt))
        }
        return out
    }
}
