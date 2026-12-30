import Foundation

/// Kısa süreli bir gösterim: ✓ (biten iş) ve / ya da yazı.
struct DropNotice: Equatable {
    var check = false
    /// ✓ yerine ✕ ve kırmızı kenar.
    var isError = false
    var text: String?
    var seconds = 5.0
    /// Tıklanana kadar kalır (acil ntfy mesajı).
    var sticky = false
    /// Tıklanınca terminali öne gelecek oturum.
    var sessionId: String?
}

/// Oturumlardan, bildirimlerden ve imleçten damlanın ne göstereceğine karar verir. Saf mantık; çizim ve zamanlayıcı içermez.
struct DropDirector {
    struct Display: Equatable {
        var state = DropState.idle
        var label = DropLabel.none
        var codex = false
        var subtasks = 0
        /// Ana damlanın sıvısı Claude limitini mi gösteriyor?
        var claudeLiquid = false
        var openWidth = K.openW
        var codexOpenWidth = K.codexOpenW
        var textWidth = K.askW
        /// Tıklanınca öne getirilecek oturum.
        var sessionId: String?
        var isError = false
    }

    /// Yanıt bekleyen izin istekleri, eskiden yeniye. Her şeyin önünde, tek tek gösterilir.
    var requests: [PermissionRequest] = []
    var sessions: [AgentSession] = []
    var fiveHour: Double?
    var week: Double?
    /// Yazılı bildirimler açık mı? Kapalıyken ✓ ve bekleme rengi yine görünür.
    var showsText = true
    /// Limitler sürekli açık dursun.
    var pinned = false
    var hovering = false
    /// Referans biriminde Dock'un yanındaki yer.
    var room = 400.0

    private(set) var notice: DropNotice?
    private var noticeStart = 0.0

    /// Yeni bildirim eskisinin yerine geçer; acil olan tıklanana kadar yerini bırakmaz.
    mutating func post(_ n: DropNotice, now: TimeInterval) {
        if notice?.sticky == true && !n.sticky { return }
        var n = n
        if !showsText { n.text = nil; n.sticky = false }
        guard n.check || n.text != nil else { return }
        notice = n
        noticeStart = now
    }

    mutating func dismissNotice() { notice = nil }

    /// Süresi dolan bildirimi kaldırır. Bir sonraki değişikliğe kalan süreyi döner.
    mutating func expire(now: TimeInterval) -> TimeInterval? {
        guard let n = notice else { return nil }
        let t = now - noticeStart
        if n.check && t < K.doneSeconds { return K.doneSeconds - t }
        guard n.text != nil else { notice = nil; return nil }
        if n.sticky { return nil }
        let end = (n.check ? K.doneSeconds : 0) + n.seconds
        if t >= end { notice = nil; return nil }
        return end - t
    }

    func display(now: TimeInterval) -> Display {
        var d = Display()
        let working = sessions.filter { $0.state == .working }
        let codexWorking = working.contains { $0.source == .codex }
        let others = working.filter { $0.source != .codex }
        // Codex tek başına çalışıyorsa Claude'un yerine geçer
        d.codex = codexWorking && !others.isEmpty
        d.claudeLiquid = working.contains { $0.source == .claude } || (working.isEmpty && fiveHour != nil)
        let extra = max(0, (others.isEmpty ? working.count : others.count) - 1)
        d.subtasks = room >= K.maxX ? min(extra, 3) : 0

        if let r = requests.first {
            d.state = .ask
            d.sessionId = r.sessionId
            fit(r, into: &d)
            return d
        }

        if let n = notice {
            d.sessionId = n.sessionId
            d.isError = n.isError
            if n.check && now - noticeStart < K.doneSeconds {
                d.state = .done
                d.label = n.isError ? .cross : .check
                return d
            }
            if let text = n.text {
                d.state = .note
                fit(text, into: &d)
                return d
            }
        }

        // Bekleyenler eskiden yeniye, tek tek
        let waiting = sessions.filter { $0.state == .waiting }.sorted { $0.updatedAt < $1.updatedAt }
        if let w = waiting.first {
            d.state = .ask
            d.sessionId = w.id
            if showsText {
                let more = waiting.count > 1 ? " (+\(waiting.count - 1))" : ""
                fit([w.project + more, MessageSummary.short(w.message)].compactMap { $0 }.joined(separator: " · "), into: &d)
            } else {
                d.textWidth = K.dropW
                d.label = .text("?")
            }
            return d
        }

        if hovering || pinned {
            d.state = .open
            d.label = .limits(five: fiveHour, week: week, extra: max(0, extra - d.subtasks))
            // Yer daraldıkça: önce Codex küçük kalır, sonra yalnızca 5 saat yazılır
            if d.codex && room < K.left + K.openW + K.gap + K.codexOpenW { d.codexOpenWidth = K.dropW }
            if room < K.left + K.openW + (d.codex ? K.gap + d.codexOpenWidth : 0) { d.label = .fiveHour(fiveHour) }
            d.openWidth = min(max(d.label.width + 2 * K.textPadding, d.label == .fiveHour(fiveHour) ? 0 : K.openW), max(K.dropW, room - K.left))
            return d
        }
        d.state = working.isEmpty ? .idle : .work
        return d
    }

    /// Komutun tamamı sığmıyorsa ✓ gösterilmez: kullanıcı görmediği bir komutu onaylamamalı.
    private func fit(_ r: PermissionRequest, into d: inout Display) {
        let widest = max(K.dropW, min(K.maxRequestW, room - K.left) - (d.codex ? K.gap + K.dropW : 0))
        // Birden çok oturum açıksa hangisinin sorduğu da görünsün
        let text = sessions.count > 1 ? "\(r.project): \(r.text)" : r.text
        let whole = DropLabel.request(text, decidable: true)
        if r.isReviewable && whole.width + 2 * K.requestPadding <= widest {
            d.label = whole
        } else {
            var s = text
            while !s.isEmpty, DropLabel.request(s + "…", decidable: false).width + 2 * K.requestPadding > widest { s.removeLast() }
            d.label = .request(s == text ? s : s + "…", decidable: false)
        }
        d.textWidth = min(widest, d.label.width + 2 * K.requestPadding)
        if d.textWidth > K.maxTextW { d.subtasks = 0 }
    }

    private func fit(_ text: String, into d: inout Display) {
        let widest = max(K.dropW, min(K.maxTextW, room - K.left - (d.codex ? K.gap + K.dropW : 0)))
        d.label = .fitting(text, limit: widest - 2 * K.textPadding)
        d.textWidth = min(widest, max(d.label.width + 2 * K.textPadding, K.dropW))
    }
}
