import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var drop: DropController!
    private var server: EventServer!
    private var permissions: PermissionServer!
    /// Unanswered permission requests and when they arrived.
    private var requests: [(request: PermissionRequest, at: Date)] = []
    private var store: SessionStore!
    private var watcher: ClaudeSessionWatcher!
    private var limits: ClaudeLimits?
    private var limitsUpdatedAt: Date?
    private var limitAlerts = LimitAlertTracker()
    private var usageTimer: Timer?
    private var usageFetching = false
    private var lastUsageFetch: Date?
    private var usageError: String?
    private var lastLimitReminder: Date?
    private var keepAwake: KeepAwake!
    private let ntfy = NtfyClient()
    private weak var ntfyMenu: NSMenu?
    private var ntfyMenuOpenedAt: Date?

    /// How often /usage is read, and the reminder interval above 90%.
    static let usagePollInterval: TimeInterval = 5 * 60
    static let reminderInterval: TimeInterval = 30 * 60

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Single instance: a second copy would overwrite the port file and take over the hooks
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id)
               .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSLog("Bud: already running, closing this copy")
            NSApp.terminate(nil)
            return
        }
        Settings.register()
        store = SessionStore()
        let token = AppPaths.loadOrCreateToken()
        try? HookInstaller.writeHookScript() // keep the scripts current on every launch
        try? HookInstaller.writeStatuslineScript()
        try? HookInstaller.writePermissionScript()
        HookInstaller.refreshClaude()

        setupStatusItem()

        drop = DropController()
        drop.onClick = { [weak self] in self?.handleDropClick($0) }
        drop.onAnswer = { [weak self] in self?.answer($0, $1) }
        drop.contextMenu = { [weak self] in self?.buildMenu() }
        drop.setShowsText(Settings.showsText)
        drop.setPinned(Settings.pinLimits)
        drop.preferSolid = Settings.solidMaterial
        drop.insetRight = Settings.dockInsetRight
        drop.insetHeight = Settings.dockInsetHeight
        if Settings.dropVisible { drop.show() }

        store.onChange = { [weak self] event, _ in self?.handle(event) }

        server = EventServer(token: token, onEvent: { [weak self] event in
            MainActor.assumeIsolated { self?.store.apply(event) }
        }, onLimits: { [weak self] limits in
            MainActor.assumeIsolated { self?.handleLimits(limits) }
        })
        server.start()

        permissions = PermissionServer(onRequest: { [weak self] in self?.receive($0) },
                                       onCancel: { [weak self] id in self?.dropRequests { $0.id == id } })
        permissions.start()

        // ~/.claude/sessions: follows open Claude sessions and their waiting state without hooks
        watcher = ClaudeSessionWatcher { [weak self] event in self?.store.apply(event) }
        watcher.start()

        // ntfy subscriptions
        NtfySubscribeDialog.installEditMenu()
        ntfy.onMessages = { [weak self] in self?.handleNtfy($0) }
        ntfy.onChange = { [weak self] in self?.updateStatusIcon() }
        ntfy.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ntfy.reconnectAll() }
        }

        // Keep awake: restore an unfinished period
        keepAwake = KeepAwake(keepDisplayOn: Settings.awakeKeepDisplay, whileAgentsWork: Settings.awakeWhileAgents)
        keepAwake.onExpire = { [weak self] in
            guard let self else { return }
            self.drop.post(DropNotice(text: L("Keep awake ended", "Uyanık tutma bitti")))
            if Settings.systemNotifications { Notifier.post(title: L("Keep awake ended", "Uyanık tutma bitti"), body: L("Your Mac is back to its normal sleep settings.", "Mac yeniden normal uyku ayarlarına döndü.")) }
        }
        keepAwake.onChange = { [weak self] in self?.updateStatusIcon() }
        keepAwake.restore()

        // Claude limits: desktop app sessions do not run a statusline, so read them with /usage
        refreshUsage(force: true)
        let t = Timer(timeInterval: Self.usagePollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshUsage(force: true) }
        }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        usageTimer = t

        if Settings.systemNotifications { Notifier.requestAuthorizationIfNeeded() }
        offerHookSetupOnFirstLaunch()
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
        permissions?.stop()
    }

    // MARK: - Events

    private func handle(_ event: AgentEvent?) {
        keepAwake?.agentsWorking = store.sessions.values.contains { $0.state == .working }
        updateStatusIcon()
        if let event {
            dropAnsweredRequests(event)
            if let n = notice(for: event) { drop.post(n) }
            alert(for: event)
            if event.kind == .done { refreshUsage() } // usage has changed once a turn finishes
        }
        pushState()
    }

    /// Waiting sessions are shown as a state (`pushState`); these are the short-lived ones.
    private func notice(for e: AgentEvent) -> DropNotice? {
        let id = "\(e.source.rawValue):\(e.sessionId)"
        let message = MessageSummary.short(e.message)
        func line(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }
        switch e.kind {
        case .done:
            return DropNotice(check: true, text: line(e.project, MessageSummary.duration(store.sessions[id]?.lastTurnDuration), message), sessionId: id)
        case .info: return DropNotice(text: line(e.project, message), sessionId: id)
        case .error: return DropNotice(check: true, isError: true, text: line(L("\(e.project) failed", "\(e.project) hata verdi"), message), seconds: 10, sessionId: id)
        default: return nil
        }
    }

    // MARK: - Permission requests

    private func receive(_ r: PermissionRequest) {
        guard drop.isVisible else { permissions.answer(r.id, nil); return }     // if the drop is hidden, leave the question in Claude
        requests.append((r, Date()))
        drop.setRequests(requests.map(\.request))
        if Settings.sound { Notifier.play(for: .waiting) }
    }

    private func answer(_ r: PermissionRequest, _ decision: PermissionRequest.Decision?) {
        permissions.answer(r.id, decision)
        dropRequests { $0.id == r.id }
    }

    private func dropRequests(where matches: (PermissionRequest) -> Bool) {
        requests.removeAll { matches($0.request) }
        drop.setRequests(requests.map(\.request))
    }

    /// Do not keep a request that was answered in Claude: once the session works again or finishes, the question is closed.
    private func dropAnsweredRequests(_ e: AgentEvent) {
        guard [.working, .done, .error, .sessionEnd].contains(e.kind) else { return }
        for (r, at) in requests where r.sessionId == "\(e.source.rawValue):\(e.sessionId)" && Date().timeIntervalSince(at) > 1 { answer(r, nil) }
    }

    // MARK: - Limits

    private func handleLimits(_ new: ClaudeLimits) {
        // Some sessions (no subscription, or no response yet) send no limits; keep what we have
        guard !new.isEmpty else { return }
        var merged = new
        if merged.models.isEmpty, let old = limits { merged.models = old.models } // the statusline has no per-model breakdown
        limits = merged
        limitsUpdatedAt = Date()
        let alerts = limitAlerts.check(merged)
        for a in alerts { alertLimit(a) }
        if !alerts.isEmpty { lastLimitReminder = Date() }
        remindIfLimitHigh()
        pushLimits()
    }

    /// Reads limits with `claude -p /usage`. At most once a minute unless forced.
    private func refreshUsage(force: Bool = false) {
        guard !usageFetching else { return }
        if !force, let last = lastUsageFetch, Date().timeIntervalSince(last) < 60 { return }
        usageFetching = true
        ClaudeUsageFetcher.fetch { [weak self] result in
            guard let self else { return }
            self.usageFetching = false
            self.lastUsageFetch = Date()
            switch result {
            case .success(let l): self.usageError = nil; self.handleLimits(l)
            case .failure(let e): self.usageError = e.localizedDescription; NSLog("Bud: \(e.localizedDescription)")
            }
        }
    }

    /// Reminds every 30 minutes that little is left while a window is above 90%.
    private func remindIfLimitHigh(now: Date = Date()) {
        guard Settings.limitReminders, let limits else { return }
        let high = ClaudeLimits.Window.allCases
            .compactMap { w in limits[w].map { (w, $0) } }
            .filter { $0.1.usedPercent >= 90 && $0.1.usedPercent < 100 }
            .max { $0.1.usedPercent < $1.1.usedPercent }
        guard let (w, v) = high else { return }
        if let last = lastLimitReminder, now.timeIntervalSince(last) < Self.reminderInterval { return }
        lastLimitReminder = now
        let reset = ClaudeLimits.resetText(v.resetsAt).map { L("resets \($0)", "\($0) sıfırlanır") } ?? ""
        sendLimitAlert(title: L("Little left · \(w.shortLabel) \(percentText(v.usedPercent))", "Limit az kaldı · \(w.shortLabel) \(percentText(v.usedPercent))"),
                       message: reset, sound: .waiting)
    }

    private func pushLimits() {
        // Do not show the old percentage of a window that has expired
        func used(_ w: LimitWindow?) -> Double? { w.flatMap { ($0.resetsAt ?? .distantFuture) > Date() ? $0.usedPercent : nil } }
        drop.setLimits(fiveHour: used(limits?.fiveHour), week: used(limits?.sevenDay))
    }

    private func alertLimit(_ a: LimitAlertTracker.Alert) {
        let title = a.threshold >= 100 ? L("\(a.window.label) reached", "\(a.window.label) doldu") : "\(a.window.label) \(percentText(a.usedPercent))"
        let reset = ClaudeLimits.resetText(a.resetsAt).map { L("resets \($0)", "\($0) sıfırlanır") } ?? ""
        sendLimitAlert(title: title, message: reset,
                       sound: a.threshold >= 90 ? .error : .waiting)
    }

    private func sendLimitAlert(title: String, message: String, sound: AgentEventKind) {
        drop.post(DropNotice(text: [title, message].filter { !$0.isEmpty }.joined(separator: " · "), seconds: 8))
        if Settings.sound { Notifier.play(for: sound) }
        if Settings.systemNotifications { Notifier.post(title: "Claude: \(title)", body: message) }
    }

    // MARK: - ntfy

    /// Of messages arriving together, the most important one goes to the drop and all of them to the menu.
    private func handleNtfy(_ items: [NtfyItem]) {
        // Muted topics and the lowest priority (1) only go to the menu
        let audible = items.filter { !$0.muted && $0.message.priority > 1 }
        guard let top = audible.enumerated().max(by: {
            ($0.element.message.priority, $0.offset) < ($1.element.message.priority, $1.offset)
        })?.element else { return }
        let m = top.message
        let more = audible.count > 1 ? " (+\(audible.count - 1))" : ""
        drop.post(DropNotice(text: [Self.ntfyTitle(top) + more, MessageSummary.short(m.message, limit: 120)]
                                .compactMap { $0 }.joined(separator: " · "),
                             seconds: m.priority == 4 ? 12 : 8, sticky: m.priority >= 5))
        if Settings.sound, m.priority >= 3 { Notifier.play(for: m.priority >= 4 ? .waiting : .info) }
        if Settings.systemNotifications {
            // Do not flood the screen with notifications after a long outage
            for i in audible.count > 3 ? [top] : audible {
                Notifier.post(title: Self.ntfyTitle(i) + (audible.count > 3 ? more : ""),
                              body: MessageSummary.short(i.message.message, limit: 200) ?? i.source)
            }
        }
    }

    private static func ntfyTitle(_ i: NtfyItem) -> String {
        [i.message.emoji, i.message.title ?? i.source].compactMap { $0 }.joined(separator: " ")
    }

    private func buildNtfyMenu() -> NSMenuItem {
        let sub = NSMenu()
        sub.delegate = self         // messages count as read when it closes
        ntfyMenu = sub

        for i in ntfy.history.prefix(12) {
            let time = Date(timeIntervalSince1970: TimeInterval(i.message.time)).formatted(date: .omitted, time: .shortened)
            let text = i.message.title ?? MessageSummary.short(i.message.message, limit: 60) ?? L("(empty message)", "(boş mesaj)")
            let item = action("\(i.source): \(text) — \(time)", #selector(openNtfyMessage(_:)))
            item.representedObject = i.message
            item.image = NSImage(systemSymbolName: i.unread ? "circle.fill" : "circle", accessibilityDescription: i.unread ? L("unread", "okunmadı") : L("read", "okundu"))
            item.toolTip = [String(i.message.message.prefix(600)), L("Click: ", "Tıkla: ") + (i.message.click?.absoluteString ?? L("copy the message", "mesajı kopyala"))]
                .joined(separator: "\n\n")
            sub.addItem(item)
        }
        if ntfy.history.isEmpty {
            let empty = NSMenuItem(title: ntfy.subscriptions.isEmpty ? L("No subscriptions yet", "Henüz abonelik yok") : L("No new messages", "Yeni mesaj yok"), action: nil, keyEquivalent: "")
            sub.addItem(empty)
        }
        sub.addItem(.separator())

        for s in ntfy.subscriptions {
            let status = ntfy.status[s.id]
            let item = NSMenuItem(title: "\(s.displayName) — \(s.muted ? L("muted", "sessiz") : status?.label ?? "")", action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: status == .connected ? (s.muted ? "bell.slash" : "bell") : "bell.badge.slash",
                                 accessibilityDescription: nil)
            item.toolTip = "\(s.server)/\(s.topic)"
            let own = NSMenu()
            for (title, sel, on) in [(L("Mute", "Sessize al"), #selector(toggleNtfyMuted(_:)), s.muted),
                                     (L("Reconnect", "Yeniden bağlan"), #selector(reconnectNtfy(_:)), false),
                                     (L("Unsubscribe", "Aboneliği kaldır"), #selector(removeNtfy(_:)), false)] {
                let i = toggle(title, on, sel)
                i.representedObject = s.id
                own.addItem(i)
            }
            item.submenu = own
            sub.addItem(item)
        }
        sub.addItem(action(L("Subscribe…", "Abone ol…"), #selector(addNtfy)))

        let unread = ntfy.unreadCount
        let item = NSMenuItem(title: L("ntfy messages", "ntfy bildirimleri") + (unread > 0 ? L(" — \(unread) new", " — \(unread) yeni") : ""), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: unread > 0 ? "bell.badge" : "bell", accessibilityDescription: nil)
        item.submenu = sub
        return item
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === ntfyMenu { ntfyMenuOpenedAt = Date() }
    }

    /// Do not mark as read if the pointer only passed over it.
    func menuDidClose(_ menu: NSMenu) {
        guard menu === ntfyMenu, let opened = ntfyMenuOpenedAt else { return }
        ntfyMenuOpenedAt = nil
        if Date().timeIntervalSince(opened) > 0.8 { ntfy.markAllRead() }
    }

    @objc private func addNtfy() {
        guard let i = NtfySubscribeDialog.run(alreadySubscribed: ntfy.contains(server:topic:)) else { return }
        do { try ntfy.add(server: i.server, topic: i.topic, name: i.name, token: i.token) }
        catch { showAlert(L("Could not subscribe", "Abone olunamadı"), error.localizedDescription) }
    }

    @objc private func openNtfyMessage(_ sender: NSMenuItem) {
        guard let m = sender.representedObject as? NtfyMessage else { return }
        if let url = m.click { NSWorkspace.shared.open(url); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(m.message, forType: .string)
    }

    @objc private func toggleNtfyMuted(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { ntfy.toggleMuted(id) }
    }

    @objc private func reconnectNtfy(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { ntfy.reconnect(id) }
    }

    @objc private func removeNtfy(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { ntfy.remove(id) }
    }

    private func pushState() { drop.setSessions(store.sorted) }

    private func alert(for event: AgentEvent) {
        let alertKinds: [AgentEventKind] = [.done, .waiting, .error, .info]
        guard alertKinds.contains(event.kind) else { return }
        if Settings.quietWhenTerminalFront, isAgentAppFrontmost(event) { return }
        // The permission request already appeared in the drop, with its own sound
        if event.kind == .waiting, requests.contains(where: { $0.request.sessionId == "\(event.source.rawValue):\(event.sessionId)" }) { return }
        if Settings.sound { Notifier.play(for: event.kind) }
        if Settings.systemNotifications {
            let what: String
            switch event.kind {
            case .done: what = L("is done", "bitti")
            case .waiting: what = L("is waiting for you", "seni bekliyor")
            case .error: what = L("failed", "hata verdi")
            default: what = L("sent a notice", "bildirim")
            }
            Notifier.post(title: "\(event.project) \(what)",
                          body: MessageSummary.short(event.message, limit: 200) ?? event.source.displayName)
        }
    }

    /// Do not make noise if the agent's terminal is already in front.
    private func isAgentAppFrontmost(_ event: AgentEvent) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              let term = event.termProgram, let ids = TerminalFocuser.bundleIds[term] else { return false }
        return ids.contains(front)
    }

    /// Brings the shown session's app to the front; without one, the most urgent or a working session.
    private func handleDropClick(_ id: String?) {
        let session = id.flatMap(store.acknowledge) ?? store.acknowledgeMostUrgent()
            ?? store.sorted.first { $0.state == .working }
        if let session { TerminalFocuser.focus(session) }
    }

    // MARK: - Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "drop", accessibilityDescription: "Bud")
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func updateStatusIcon() {
        let waiting = store.sessions.values.filter { $0.state == .waiting }.count
        let working = store.sessions.values.contains { $0.state == .working }
        let symbol = waiting > 0 ? "exclamationmark.square.fill" : (working ? "drop.fill" : "drop")
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Bud")
        statusItem.button?.image?.isTemplate = true
        // A small sign while keeping awake (☕︎)
        let awake = keepAwake?.isHolding == true ? " ☕︎" : ""
        let unread = ntfy.unreadCount > 0 ? " ✉︎\(ntfy.unreadCount)" : ""
        statusItem.button?.title = (waiting > 0 ? " \(waiting)" : "") + unread + awake
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }  // the ntfy submenu also uses us as its delegate
        refreshUsage() // fresh for the next time it opens (at most once a minute)
        menu.removeAllItems()
        buildMenu().items.forEach { item in
            item.menu?.removeItem(item)
            menu.addItem(item)
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        let header = NSMenuItem(title: L("Agent sessions", "Agent oturumları"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let sessions = store.sorted
        if sessions.isEmpty {
            let empty = NSMenuItem(title: L("  No sessions right now", "  Şu an takip edilen oturum yok"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for s in sessions.prefix(12) {
                let item = NSMenuItem(title: "\(s.project) — \(s.state.label)", action: #selector(focusSession(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = s.id
                item.image = NSImage(systemSymbolName: s.state.symbol, accessibilityDescription: nil)
                item.toolTip = [s.source.displayName, s.cwd, MessageSummary.short(s.message, limit: 300)]
                    .compactMap { $0 }.joined(separator: "\n")
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let limitsHeader = NSMenuItem(title: L("Claude limits", "Claude limitleri"), action: nil, keyEquivalent: "")
        limitsHeader.isEnabled = false
        menu.addItem(limitsHeader)
        if let limits, !limits.isEmpty {
            var rows: [(String, LimitWindow)] = ClaudeLimits.Window.allCases.compactMap { w in limits[w].map { (w.label, $0) } }
            rows += limits.models.map { (L("Weekly · \($0.name)", "Haftalık · \($0.name)"), $0.window) }
            for (label, v) in rows {
                var title = "\(label): \(percentText(v.usedPercent))"
                if let r = ClaudeLimits.resetText(v.resetsAt) { title += L(" — resets \(r)", " — \(r) sıfırlanır") }
                // Enabled so that it is not gray; clicking refreshes the limits
                let item = action(title, #selector(refreshLimitsNow))
                item.image = NSImage(systemSymbolName: v.usedPercent >= 90 ? "exclamationmark.triangle.fill" : "gauge.with.dots.needle.33percent",
                                     accessibilityDescription: nil)
                if let at = limitsUpdatedAt {
                    item.toolTip = L("Updated \(at.formatted(date: .omitted, time: .shortened)) · click to refresh", "Son güncelleme: \(at.formatted(date: .omitted, time: .shortened)) · tıkla: yenile")
                }
                menu.addItem(item)
            }
        } else {
            let hint = usageError.map { L("  Could not read: \($0)", "  Okunamadı: \($0)") } ?? L("  Loading…", "  Yükleniyor…")
            let item = action(hint, #selector(refreshLimitsNow))
            item.toolTip = L("Click to try again", "Tıkla: yeniden dene")
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(buildNtfyMenu())
        menu.addItem(buildAwakeMenu())

        menu.addItem(.separator())
        menu.addItem(action(drop.isVisible ? L("Hide the drop", "Damlayı gizle") : L("Show the drop", "Damlayı göster"), #selector(toggleDrop)))

        let prefs = NSMenu()
        prefs.addItem(toggle(L("Sounds", "Ses"), Settings.sound, #selector(toggleSound)))
        prefs.addItem(toggle(L("macOS notifications", "macOS bildirimleri"), Settings.systemNotifications, #selector(toggleNotifications),
                             enabled: Notifier.canUseSystemNotifications))
        prefs.addItem(toggle(L("Quiet while the terminal is in front", "Terminal öndeyken sessiz"), Settings.quietWhenTerminalFront, #selector(toggleQuiet)))
        prefs.addItem(toggle(L("Text in the drop", "Yazılı bildirimler"), Settings.showsText, #selector(toggleShowsText)))
        prefs.addItem(toggle(L("Always show limits", "Limitler sürekli açık dursun"), Settings.pinLimits, #selector(togglePinLimits)))
        prefs.addItem(toggle(L("Remind me when a limit passes 90%", "Limit %90'ı geçince ara ara hatırlat"), Settings.limitReminders, #selector(toggleLimitReminders)))
        prefs.addItem(toggle(L("Open at login", "Oturum açınca başlat"), SMAppService.mainApp.status == .enabled, #selector(toggleLogin),
                             enabled: Notifier.canUseSystemNotifications))
        let hooks = NSMenu()
        hooks.addItem(toggle("Claude Code", HookInstaller.isClaudeInstalled(), #selector(toggleClaudeHooks)))
        hooks.addItem(toggle(L("Answer permissions from the drop", "İzinleri damladan yanıtla"), HookInstaller.isPermissionInstalled(), #selector(togglePermission)))
        hooks.addItem(toggle(L("Claude limits (statusline)", "Claude limitleri (statusline)"), HookInstaller.isStatuslineInstalled(), #selector(toggleStatusline)))
        hooks.addItem(toggle("Codex", HookInstaller.isCodexInstalled(), #selector(toggleCodexHooks)))
        let hooksItem = NSMenuItem(title: L("Connections", "Bağlantılar"), action: nil, keyEquivalent: "")
        hooksItem.submenu = hooks
        prefs.addItem(.separator())
        prefs.addItem(hooksItem)
        let languages = NSMenu()
        for (i, l) in Language.allCases.enumerated() {
            let item = toggle(l.name, Language.current == l, #selector(chooseLanguage(_:)))
            item.tag = i
            languages.addItem(item)
        }
        let languageItem = NSMenuItem(title: L("Language", "Dil"), action: nil, keyEquivalent: "")
        languageItem.submenu = languages
        prefs.addItem(languageItem)
        let prefsItem = NSMenuItem(title: L("Settings", "Ayarlar"), action: nil, keyEquivalent: "")
        prefsItem.submenu = prefs
        menu.addItem(prefsItem)

        // Trying out states and alignment: shown when the menu is opened with ⌥ held down
        if NSEvent.modifierFlags.contains(.option) { menu.addItem(buildDeveloperMenu()) }

        menu.addItem(.separator())
        menu.addItem(action(L("Quit Bud", "Bud'dan çık"), #selector(quit), key: "q"))
        return menu
    }

    private func buildDeveloperMenu() -> NSMenuItem {
        let test = NSMenu()
        test.addItem(action(L("Working", "Çalışıyor"), #selector(testWorking)))
        test.addItem(action(L("Waiting", "Bekliyor"), #selector(testWaiting)))
        test.addItem(action(L("Permission request", "İzin istiyor"), #selector(testPermission)))
        test.addItem(action(L("Done", "Bitti"), #selector(testDone)))
        test.addItem(action(L("Error", "Hata"), #selector(testError)))
        test.addItem(action(L("Several sessions", "Birkaç oturum birden"), #selector(testMany)))
        test.addItem(action(L("Clear examples", "Örnekleri temizle"), #selector(testClear)))
        test.addItem(.separator())
        test.addItem(toggle(L("Slow motion", "Ağır çekim"), drop.slowMotion, #selector(toggleSlowMotion)))
        test.addItem(toggle(L("Show alignment", "Hizayı göster"), drop.showGuides, #selector(toggleGuides)))
        for (i, title) in Self.insetSteps.map(\.0).enumerated() {
            let item = action(title, #selector(nudgeInset(_:)))
            item.tag = i
            test.addItem(item)
        }
        if #available(macOS 26, *) { test.addItem(toggle(L("Solid color instead of glass", "Cam yerine düz renk"), Settings.solidMaterial, #selector(toggleSolid))) }
        let item = NSMenuItem(title: L("Developer", "Geliştirici"), action: nil, keyEquivalent: "")
        item.submenu = test
        return item
    }

    private func action(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    private func toggle(_ title: String, _ on: Bool, _ sel: Selector, enabled: Bool = true) -> NSMenuItem {
        let i = action(title, sel)
        i.state = on ? .on : .off
        if !enabled { i.action = nil; i.toolTip = L("Only available when running as an app bundle", "Uygulama .app paketi olarak çalışırken kullanılabilir") }
        return i
    }

    // MARK: - Menu actions

    @objc private func focusSession(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let s = store.sessions[id] else { return }
        TerminalFocuser.focus(s)
    }

    @objc private func toggleDrop() {
        if drop.isVisible { drop.hide() } else { drop.show() }
        Settings.dropVisible = drop.isVisible
    }

    /// The edge of the Dock's glass may differ slightly from the measured frame; manual fine-tuning.
    private static var insetSteps: [(String, Double, Double)] { [
        (L("Move edge right", "Kenarı sağa al"), 0.5, 0), (L("Move edge left", "Kenarı sola al"), -0.5, 0), (L("Increase height", "Yüksekliği artır"), 0, 1), (L("Decrease height", "Yüksekliği azalt"), 0, -1),
    ] }

    @objc private func nudgeInset(_ sender: NSMenuItem) {
        let (_, dx, dh) = Self.insetSteps[sender.tag]
        Settings.dockInsetRight += dx
        Settings.dockInsetHeight += dh
        drop.insetRight = Settings.dockInsetRight
        drop.insetHeight = Settings.dockInsetHeight
    }

    @objc private func toggleSlowMotion() { drop.slowMotion.toggle() }
    @objc private func toggleGuides() { drop.showGuides.toggle() }
    @objc private func toggleSolid() {
        Settings.solidMaterial.toggle()
        drop.preferSolid = Settings.solidMaterial
    }

    @objc private func chooseLanguage(_ sender: NSMenuItem) {
        Language.current = Language.allCases[sender.tag]
        drop.refresh()      // rewrite the text that is showing
    }

    @objc private func toggleSound() { Settings.sound.toggle() }
    @objc private func toggleQuiet() { Settings.quietWhenTerminalFront.toggle() }
    @objc private func toggleShowsText() {
        Settings.showsText.toggle()
        drop.setShowsText(Settings.showsText)
    }
    @objc private func toggleNotifications() {
        Settings.systemNotifications.toggle()
        if Settings.systemNotifications { Notifier.requestAuthorizationIfNeeded() }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            showAlert(L("Could not change \"Open at login\"", "Oturum açınca başlatma ayarlanamadı"), error.localizedDescription)
        }
    }

    @objc private func toggleClaudeHooks() {
        let r = HookInstaller.isClaudeInstalled() ? HookInstaller.uninstallClaude() : HookInstaller.installClaude()
        showAlert("Claude Code", r.message)
    }

    // MARK: - Keep awake

    private static var awakeOptions: [(String, TimeInterval?)] { [
        (L("1 hour", "1 saat"), 3600), (L("4 hours", "4 saat"), 4 * 3600), (L("8 hours", "8 saat"), 8 * 3600), (L("Indefinitely", "Süresiz"), nil),
    ] }

    private func buildAwakeMenu() -> NSMenuItem {
        let sub = NSMenu()
        let off = action(L("Off", "Kapalı"), #selector(awakeOff))
        off.state = keepAwake.isActive ? .off : .on
        sub.addItem(off)
        for (i, (title, duration)) in Self.awakeOptions.enumerated() {
            let item = action(title, #selector(awakeStart(_:)))
            item.tag = i
            if case .indefinite = keepAwake.mode, duration == nil { item.state = .on }
            sub.addItem(item)
        }
        sub.addItem(.separator())
        sub.addItem(toggle(L("Keep the display on too", "Ekranı da açık tut"), Settings.awakeKeepDisplay, #selector(toggleAwakeDisplay)))
        sub.addItem(toggle(L("Keep awake while an agent works", "Agent çalışırken uyanık tut"), Settings.awakeWhileAgents, #selector(toggleAwakeWhileAgents)))

        var title = L("Keep awake", "Uyanık tut")
        if let status = keepAwake.statusText() { title += " — \(status)" }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: keepAwake.isHolding ? "cup.and.saucer.fill" : "cup.and.saucer",
                             accessibilityDescription: nil)
        item.submenu = sub
        return item
    }

    @objc private func awakeStart(_ sender: NSMenuItem) {
        let (title, duration) = Self.awakeOptions[sender.tag]
        keepAwake.start(duration)
        let what = Settings.awakeKeepDisplay ? L("Mac and display", "Mac ve ekran") : "Mac"
        drop.post(DropNotice(text: L("\(what) will stay awake · \(title.lowercased())", "\(what) uyumayacak · \(title.lowercased())")))
    }

    @objc private func awakeOff() { keepAwake.stop() }

    @objc private func toggleAwakeDisplay() {
        Settings.awakeKeepDisplay.toggle()
        keepAwake.keepDisplayOn = Settings.awakeKeepDisplay
    }

    @objc private func toggleAwakeWhileAgents() {
        Settings.awakeWhileAgents.toggle()
        keepAwake.whileAgentsWork = Settings.awakeWhileAgents
    }

    @objc private func refreshLimitsNow() { refreshUsage(force: true) }

    @objc private func togglePinLimits() {
        Settings.pinLimits.toggle()
        drop.setPinned(Settings.pinLimits)
    }

    @objc private func toggleLimitReminders() {
        Settings.limitReminders.toggle()
        if Settings.limitReminders { lastLimitReminder = nil; remindIfLimitHigh() }
    }

    @objc private func togglePermission() {
        let r = HookInstaller.isPermissionInstalled() ? HookInstaller.uninstallPermission() : HookInstaller.installPermission()
        showAlert(L("Answer permissions from the drop", "İzinleri damladan yanıtla"), r.message)
    }

    @objc private func toggleStatusline() {
        let r = HookInstaller.isStatuslineInstalled() ? HookInstaller.uninstallStatusline() : HookInstaller.installStatusline()
        showAlert(L("Claude limits", "Claude limitleri"), r.message)
    }

    @objc private func toggleCodexHooks() {
        let r = HookInstaller.isCodexInstalled() ? HookInstaller.uninstallCodex() : HookInstaller.installCodex()
        showAlert("Codex", r.message)
    }

    private func fake(_ kind: AgentEventKind, _ message: String? = nil, id: String = "demo", source: AgentSource = .claude) {
        store.apply(AgentEvent(source: source, kind: kind, sessionId: id, cwd: nil, message: message,
                               termProgram: nil, title: L("demo-project", "demo-proje")))
    }
    @objc private func testWorking() { fake(.working) }
    @objc private func testWaiting() { fake(.waiting, L("Needs permission to run a command", "Bash komutu için izin istiyor")) }
    @objc private func testPermission() {
        receive(PermissionRequest(id: UUID(), sessionId: "claude:demo", project: L("demo-project", "demo-proje"), text: "npm test", isReviewable: true))
    }
    @objc private func testDone() { fake(.done, L("Tests pass, 3 files changed", "Testler geçti, 3 dosya değişti")) }
    @objc private func testError() { fake(.error, L("Build failed", "Derleme başarısız")) }
    @objc private func testMany() {
        for i in 1...4 { fake(.working, id: "demo\(i)") }
        fake(.working, source: .codex)
    }
    @objc private func testClear() {
        for id in ["demo", "demo1", "demo2", "demo3", "demo4"] { fake(.sessionEnd, id: id) }
        fake(.sessionEnd, source: .codex)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - First launch

    private func offerHookSetupOnFirstLaunch() {
        let key = "didOfferHookSetup"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)

        let claudeExists = FileManager.default.fileExists(atPath: AppPaths.home.appendingPathComponent(".claude").path)
        let codexExists = FileManager.default.fileExists(atPath: AppPaths.home.appendingPathComponent(".codex").path)
        guard claudeExists || codexExists else { return }

        let names = [claudeExists ? "Claude Code" : nil, codexExists ? "Codex" : nil].compactMap { $0 }.joined(separator: L(" and ", " ve "))
        let alert = NSAlert()
        alert.messageText = L("Connect \(names)?", "\(names) bağlansın mı?")
        alert.informativeText = L("""
            Bud adds a small hook to their settings files so it knows when an agent finishes or needs you, and connects the \
            statusline to show Claude limits (if you already have a statusline, it keeps working as before). \
            A backup is made first, and you can undo this from the menu at any time.
            """, """
            Bud, agent'lar bittiğinde ya da seni beklediğinde haber alabilmek için ayar dosyalarına küçük bir hook ekler; \
            Claude limitlerini görmek için statusline'ı da bağlar (varsa mevcut statusline'ın aynen çalışmaya devam eder). \
            Önce yedek alınır; menüden istediğin zaman kaldırabilirsin.
            """)
        alert.window.level = .floating
        alert.addButton(withTitle: L("Connect", "Bağla"))
        alert.addButton(withTitle: L("Not now", "Şimdi değil"))
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var lines: [String] = []
        if claudeExists {
            lines.append("Claude Code: " + HookInstaller.installClaude().message)
            lines.append("Claude limitleri: " + HookInstaller.installStatusline().message)
        }
        if codexExists { lines.append("Codex: " + HookInstaller.installCodex().message) }
        showAlert(L("Connections", "Bağlantılar"), lines.joined(separator: "\n\n"))
    }

    private func showAlert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.window.level = .floating
        NSApp.activate()
        a.runModal()
    }
}

extension SessionState {
    var symbol: String {
        switch self {
        case .waiting: return "hand.raised.fill"
        case .error: return "xmark.octagon.fill"
        case .done: return "checkmark.circle.fill"
        case .working: return "ellipsis.circle"
        case .idle: return "moon.zzz"
        }
    }
}
