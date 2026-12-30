import Foundation

/// Something shown briefly: a ✓ (finished work) and / or text.
struct DropNotice: Equatable {
    var check = false
    /// ✕ instead of ✓, with a red edge.
    var isError = false
    var text: String?
    var seconds = 5.0
    /// Stays until clicked (an urgent ntfy message).
    var sticky = false
    /// The session whose app comes to the front on click.
    var sessionId: String?
}

/// Decides what the drop shows from sessions, notices and the pointer. Pure logic: no drawing, no timers.
struct DropDirector {
    struct Display: Equatable {
        var state = DropState.idle
        var label = DropLabel.none
        var codex = false
        var subtasks = 0
        /// Does the main drop's liquid show the Claude limit?
        var claudeLiquid = false
        var openWidth = K.openW
        var codexOpenWidth = K.codexOpenW
        var textWidth = K.askW
        /// The session to bring to the front on click.
        var sessionId: String?
        var isError = false
    }

    /// Unanswered permission requests, oldest first. Shown before everything else, one at a time.
    var requests: [PermissionRequest] = []
    var sessions: [AgentSession] = []
    var fiveHour: Double?
    var week: Double?
    /// Are text notices on? When off, the ✓ and the waiting state still show.
    var showsText = true
    /// Keep the limits open all the time.
    var pinned = false
    var hovering = false
    /// Room next to the Dock, in reference units.
    var room = 400.0

    private(set) var notice: DropNotice?
    private var noticeStart = 0.0

    /// A new notice replaces the old one; an urgent one keeps its place until clicked.
    mutating func post(_ n: DropNotice, now: TimeInterval) {
        if notice?.sticky == true && !n.sticky { return }
        var n = n
        if !showsText { n.text = nil; n.sticky = false }
        guard n.check || n.text != nil else { return }
        notice = n
        noticeStart = now
    }

    mutating func dismissNotice() { notice = nil }

    /// Removes an expired notice. Returns the time left until the next change.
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
        // Codex takes Claude's place when it works alone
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

        // Waiting sessions, oldest first, one at a time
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
            // As room shrinks: first Codex stays small, then only the 5-hour value is written
            if d.codex && room < K.left + K.openW + K.gap + K.codexOpenW { d.codexOpenWidth = K.dropW }
            if room < K.left + K.openW + (d.codex ? K.gap + d.codexOpenWidth : 0) { d.label = .fiveHour(fiveHour) }
            d.openWidth = min(max(d.label.width + 2 * K.textPadding, d.label == .fiveHour(fiveHour) ? 0 : K.openW), max(K.dropW, room - K.left))
            return d
        }
        d.state = working.isEmpty ? .idle : .work
        return d
    }

    /// No ✓ unless the whole command fits: nobody should approve a command they cannot see.
    private func fit(_ r: PermissionRequest, into d: inout Display) {
        let widest = max(K.dropW, min(K.maxRequestW, room - K.left) - (d.codex ? K.gap + K.dropW : 0))
        // With several sessions open, also show which one is asking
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
