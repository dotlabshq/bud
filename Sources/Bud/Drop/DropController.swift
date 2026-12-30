import AppKit
import SwiftUI

/// Motoru, Dock konumunu, fareyi ve pencereyi bir araya getirir. Damla durunca kare döngüsü de durur.
@MainActor
final class DropController: NSObject {
    /// Damlaya tıklandı; gösterilen oturum varsa kimliği.
    var onClick: ((_ sessionId: String?) -> Void)?
    /// İzin isteği damladan yanıtlandı. `nil`: Claude'da yanıtlanacak.
    var onAnswer: ((PermissionRequest, PermissionRequest.Decision?) -> Void)?
    var contextMenu: (() -> NSMenu?)? {
        get { clicks.contextMenu }
        set { clicks.contextMenu = newValue }
    }

    private(set) var isVisible = false
    private(set) var placement: DropPlacement?
    /// Geliştirici menüsündeki "ağır çekim" (12 tick/s).
    var slowMotion = false
    var showGuides = false { didSet { model.showGuides = showGuides; if showGuides { panel.orderFrontRegardless() }; wake() } }
    var preferSolid = false { didSet { model.material = .resolve(preferSolid: preferSolid); wake() } }
    /// Dock camının ölçülen çerçeveden farkı (pt).
    var insetRight = 0.0 { didSet { locate() } }
    var insetHeight = 0.0 { didSet { locate() } }

    private let panel = OverlayPanel()
    private let clicks = ClickView()
    private let model = DropViewModel()
    private var director = DropDirector()
    private var display = DropDirector.Display()
    private var engine = DropEngine()
    private var liquid = LiquidShape(layout: .dock)
    private var link: CADisplayLink?
    private var locateTimer: Timer?
    private var noticeTimer: Timer?
    private var monitors: [Any] = []
    private var lastFrame = 0.0
    private var accumulated = 0.0
    private var time = 0.0
    private var labelShownAt = 0.0
    private var drawn: [Drop] = []
    private var shownRequest: UUID?
    /// Gerçek saatle; kare döngüsü durunca `time` ilerlemez.
    private var requestShownAt = 0.0

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    override init() {
        super.init()
        let host = NSHostingView(rootView: DropView(model: model))
        host.sizingOptions = []
        clicks.addSubview(host)
        host.autoresizingMask = [.width, .height]
        host.frame = clicks.bounds
        clicks.onClick = { [weak self] in self?.clicked(at: $0) }
        panel.contentView = clicks
        model.material = .resolve(preferSolid: false)
    }

    // MARK: - Girdiler

    func setSessions(_ s: [AgentSession]) { update { $0.sessions = s } }
    func setLimits(fiveHour: Double?, week: Double?) { update { $0.fiveHour = fiveHour; $0.week = week } }
    func setPinned(_ on: Bool) { update { $0.pinned = on } }
    func setShowsText(_ on: Bool) { update { $0.showsText = on } }

    func setRequests(_ r: [PermissionRequest]) { update { $0.requests = r } }

    func post(_ n: DropNotice) {
        let t = now
        update { $0.post(n, now: t) }
    }

    func show() {
        guard !isVisible else { return }
        isVisible = true
        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.trackPointer() } }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: moved) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { moved($0); return $0 }) { monitors.append(m) }
        locate()
        refresh()
    }

    func hide() {
        isVisible = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        locateTimer?.invalidate(); locateTimer = nil
        stopFrames()
        director.hovering = false
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
    }

    // MARK: - Durum

    private func update(_ change: (inout DropDirector) -> Void) {
        change(&director)
        refresh()
    }

    /// Yönetmenin kararını motora aktarır.
    private func refresh() {
        noticeTimer?.invalidate(); noticeTimer = nil
        if let wait = director.expire(now: now) {
            let t = Timer(timeInterval: wait + 0.01, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
            RunLoop.main.add(t, forMode: .common)
            noticeTimer = t
        }
        let d = director.display(now: now)
        engine.limit = director.fiveHour ?? 0
        // Aynı metinli yeni bir istek de baştan belirir; art arda tıklama ikincisini onaylamasın
        let newRequest = director.requests.first?.id != shownRequest
        guard d != display || engine.state != d.state || newRequest else { wake(); return }
        if newRequest || d.state != display.state || (d.label != display.label && d.state != .open) { labelShownAt = time }
        display = d
        if newRequest { shownRequest = director.requests.first?.id; requestShownAt = now }
        engine.state = d.state
        engine.codex = d.codex
        engine.subtasks = d.subtasks
        engine.openWidth = d.openWidth
        engine.codexOpenWidth = d.codexOpenWidth
        engine.textWidth = d.textWidth
        wake()
    }

    private func clicked(at p: CGPoint) {
        let id = display.sessionId
        if let r = director.requests.first {
            // Düğme yeni belirmişken yapılan tıklama büyük ihtimalle başka bir şey içindi
            guard let place = placement, now - requestShownAt > K.buttonGuard else { return }
            let m = place.reference(from: p), center = CGPoint(x: engine.drops[0].x, y: engine.drops[0].y)
            switch display.label.buttons(at: center).first(where: { $0.1.contains(m) })?.0 {
            case .allow: onAnswer?(r, .allow)
            case .deny: onAnswer?(r, .deny)
            case .open: onAnswer?(r, nil); onClick?(id)
            case nil: onClick?(id)          // yazıya tıklama yalnızca oturumu öne getirir
            }
            return
        }
        let onlyDismiss = director.notice != nil && id == nil      // oturumsuz bildirim (ntfy, limit)
        director.dismissNotice()
        refresh()
        if !onlyDismiss { onClick?(id) }
    }

    // MARK: - Dock konumu

    /// Konum doğrudan uygulanır; yay kullanılmaz, yoksa damla Dock'tan geri kalır.
    private func locate() {
        guard isVisible else { return }
        locateTimer?.invalidate()
        let t = Timer(timeInterval: engine.state == .idle && engine.isSettled ? 1 : 0.1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.locate() }
        }
        t.tolerance = t.timeInterval * 0.2
        RunLoop.main.add(t, forMode: .common)
        locateTimer = t

        guard let p = DockLocator.placement(insetRight: insetRight, insetHeight: insetHeight), p != placement else { return }
        if p.layout != engine.layout {
            engine.move(to: p.layout)
            liquid = LiquidShape(layout: p.layout)
        }
        let old = placement
        placement = p
        if p.layout != old?.layout { NSLog("Bud: damla %@", p.layout == .dock ? "Dock'un yanında" : "köşede") }
        model.placement = p
        panel.setFrame(p.panelFrame, display: true)
        director.room = p.room
        drawn = []
        refresh()
    }

    // MARK: - Fare

    private func trackPointer() {
        guard let p = placement else { return }
        let m = p.reference(from: NSEvent.mouseLocation)
        let hovering = hoverArea.contains(m)
        if hovering != director.hovering { update { $0.hovering = hovering } }
        // Dock tıklamaları asla engellenmez: yalnızca görünür damlanın üstünde yakala
        let over = engine.state != .idle && engine.drops.prefix(2).enumerated().contains { i, d in
            engine.isOut(i) && CGRect(x: d.x - d.w / 2, y: d.y - d.h / 2, width: d.w, height: d.h).contains(m)
        }
        if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
    }

    private var hoverArea: CGRect {
        let b = engine.drops[0]
        switch engine.layout {
        case .dock:
            if engine.state == .idle {
                return CGRect(x: K.D + K.hoverIdle.from, y: K.CY - K.dockH / 2, width: K.hoverIdle.to - K.hoverIdle.from, height: K.dockH)
            }
            // Boştayken Dock'un kenarından açıldıysa imleç hâlâ oradayken kapanıp yeniden açılmasın
            let from = K.D + (director.hovering ? K.hoverIdle.from : K.hoverFrom)
            return CGRect(x: from, y: K.CY - K.dockH / 2, width: max(26, b.x + b.w / 2 - from + K.hoverOver), height: K.dockH)
        case .corner:
            if engine.state == .idle { return CGRect(x: K.cornerRight - K.dropW, y: K.cornerEdgeY - 6, width: K.dropW + 20, height: 12) }
            let left = b.x - b.w / 2 - K.hoverOver
            return CGRect(x: left, y: K.cornerEdgeY - K.cornerGap - K.dropH - K.hoverOver, width: K.cornerRight - left + 20, height: K.cornerGap + K.dropH + 10)
        }
    }

    // MARK: - Kare döngüsü

    private func wake() {
        guard isVisible, placement != nil else { return }
        if link == nil {
            if engine.state == .idle && engine.isSettled && !showGuides { return }
            panel.orderFrontRegardless()
            let l = clicks.displayLink(target: self, selector: #selector(frame(_:)))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            l.add(to: .main, forMode: .common)
            link = l
            lastFrame = CACurrentMediaTime()
        }
    }

    private func stopFrames() { link?.invalidate(); link = nil }

    @objc private func frame(_ l: CADisplayLink) {
        let t = CACurrentMediaTime(), dt = min(K.maxFrameTime, max(0, t - lastFrame))
        lastFrame = t
        time += dt
        if reduceMotion {
            engine.settle()
        } else {
            accumulated += dt * (slowMotion ? 12 : K.tickHz)
            while accumulated >= 1 { engine.step(); accumulated -= 1 }
        }
        render()
        trackPointer()

        let waving = !reduceMotion && engine.state == .work && !model.scene.liquids.isEmpty
        if engine.isSettled && !waving && model.scene.labelOpacity == (display.label == .none ? 0 : 1) {
            stopFrames()
            if engine.state == .idle && !showGuides { panel.orderOut(nil) }   // ekranda hiçbir iz kalmasın
        }
    }

    private func render() {
        var s = model.scene
        let shapes = engine.drops.indices.map(engine.shape)
        if shapes != drawn {
            s.glass = liquid.outline(shapes)
            drawn = shapes
        }
        s.time = time
        s.isError = display.isError
        s.wave = engine.state == .work && !reduceMotion ? K.waveA : 0
        s.liquids = []       // Codex limiti bilinmediği için onun damlası boş çizilir
        if display.claudeLiquid, director.fiveHour != nil, engine.isOut(0),
           engine.drops[0].w <= K.liquidHiddenAbove, engine.state != .done {
            s.liquids.append(.init(drop: shapes[0], speed: engine.drops[0].vx, level: engine.level, color: DropScene.claude))
        }
        let shown = time - labelShownAt - K.textDelay
        let k = min(1, max(0, shown / K.textFade))
        s.labelOpacity = display.label == .none ? 0 : reduceMotion ? 1 : k * k * (3 - 2 * k)
        s.labels = [(display.label, CGPoint(x: engine.drops[0].x, y: engine.drops[0].y))]
        if display.codex, display.state == .open, display.codexOpenWidth > K.dropW {
            s.labels.append((.fiveHour(nil), CGPoint(x: engine.drops[1].x, y: engine.drops[1].y)))
        }
        model.scene = s
    }
}
