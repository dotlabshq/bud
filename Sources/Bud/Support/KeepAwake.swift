import Foundation
import IOKit.pwr_mgt

/// Mac'i (ve isteğe bağlı ekranı) uykudan alıkoyar: 1 / 4 / 8 saat, süresiz ya da agent çalışırken.
/// macOS güç yönetimi "assertion"ı kullanır; uygulama kapanınca sistem onu kendiliğinden bırakır.
/// Not: Kapak kapatılınca uyku bunlarla engellenemez (harici ekran + güç bağlı değilse).
@MainActor
final class KeepAwake {
    enum Mode: Equatable {
        case off
        case until(Date)
        case indefinite
    }

    /// Güç yönetimi çağrıları; testlerde sahtesi verilir.
    struct Power {
        var create: (_ reason: String, _ display: Bool) -> IOPMAssertionID?
        var release: (IOPMAssertionID) -> Void

        static let system = Power(
            create: { reason, display in
                let type = (display ? kIOPMAssertionTypePreventUserIdleDisplaySleep
                                    : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
                var id: IOPMAssertionID = 0
                let r = IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
                return r == kIOReturnSuccess ? id : nil
            },
            release: { _ = IOPMAssertionRelease($0) }
        )
    }

    private(set) var mode: Mode = .off
    /// Ekran da açık kalsın mı (kapalıysa yalnızca sistem uykusu engellenir, ekran kararabilir).
    var keepDisplayOn: Bool { didSet { if oldValue != keepDisplayOn { apply(force: true) } } }
    /// "Agent çalışırken uyanık tut" açık mı ve şu an çalışan agent var mı.
    var whileAgentsWork: Bool { didSet { apply() } }
    var agentsWorking = false { didSet { if oldValue != agentsWorking { apply() } } }

    /// Süre dolunca çağrılır (damla ve bildirim için).
    var onExpire: (() -> Void)?
    var onChange: (() -> Void)?

    private let power: Power
    private let defaults: UserDefaults?
    private var assertion: IOPMAssertionID?
    private var assertionIsDisplay = false
    private var timer: Timer?

    init(power: Power = .system, defaults: UserDefaults? = .standard, keepDisplayOn: Bool = true, whileAgentsWork: Bool = false) {
        self.power = power
        self.defaults = defaults
        self.keepDisplayOn = keepDisplayOn
        self.whileAgentsWork = whileAgentsWork
    }

    /// Uygulama yeniden açıldığında yarım kalan süreyi geri yükler.
    func restore(now: Date = Date()) {
        guard let d = defaults else { return }
        if d.bool(forKey: "keepAwakeIndefinite") {
            start(nil)
        } else if let end = d.object(forKey: "keepAwakeUntil") as? Date, end > now {
            start(until: end)
        }
    }

    /// nil = süresiz.
    func start(_ duration: TimeInterval?, now: Date = Date()) {
        if let duration { start(until: now.addingTimeInterval(duration)) }
        else {
            mode = .indefinite
            persist()
            scheduleExpiry()
            apply()
        }
    }

    private func start(until end: Date) {
        mode = .until(end)
        persist()
        scheduleExpiry()
        apply()
    }

    func stop() {
        mode = .off
        persist()
        scheduleExpiry()
        apply()
    }

    /// Süre dolduysa kapatır (zamanlayıcıdan ve testlerden çağrılır).
    func checkExpiry(now: Date = Date()) {
        guard case .until(let end) = mode, end <= now else { return }
        stop()
        onExpire?()
    }

    var isActive: Bool { mode != .off }
    /// Assertion şu an tutuluyor mu (elle açılmış ya da agent çalıştığı için).
    var isHolding: Bool { assertion != nil }

    func remaining(now: Date = Date()) -> TimeInterval? {
        if case .until(let end) = mode { return max(0, end.timeIntervalSince(now)) }
        return nil
    }

    /// Menü için: "3 sa 12 dk kaldı", "süresiz", "agent çalışırken"
    func statusText(now: Date = Date()) -> String? {
        switch mode {
        case .indefinite: return "süresiz"
        case .until:
            guard let r = remaining(now: now) else { return nil }
            let m = Int((r / 60).rounded(.up))
            if m < 60 { return "\(m) dk kaldı" }
            return m % 60 == 0 ? "\(m / 60) sa kaldı" : "\(m / 60) sa \(m % 60) dk kaldı"
        case .off:
            return whileAgentsWork && agentsWorking ? "agent çalışıyor" : nil
        }
    }

    // MARK: - İç işler

    private func apply(force: Bool = false) {
        let want = mode != .off || (whileAgentsWork && agentsWorking)
        if let id = assertion, !want || force || assertionIsDisplay != keepDisplayOn {
            power.release(id)
            assertion = nil
        }
        if want && assertion == nil {
            assertion = power.create("Bud keep awake", keepDisplayOn)
            assertionIsDisplay = keepDisplayOn
        }
        onChange?()
    }

    private func scheduleExpiry() {
        timer?.invalidate()
        timer = nil
        guard case .until(let end) = mode else { return }
        let t = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkExpiry() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func persist() {
        guard let d = defaults else { return }
        switch mode {
        case .off:
            d.removeObject(forKey: "keepAwakeUntil"); d.set(false, forKey: "keepAwakeIndefinite")
        case .until(let end):
            d.set(end, forKey: "keepAwakeUntil"); d.set(false, forKey: "keepAwakeIndefinite")
        case .indefinite:
            d.removeObject(forKey: "keepAwakeUntil"); d.set(true, forKey: "keepAwakeIndefinite")
        }
    }
}
