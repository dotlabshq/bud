import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac (and optionally the display) awake: 1 / 4 / 8 hours, indefinitely, or while an agent works.
/// Uses a macOS power assertion; the system releases it when the app quits.
/// Note: this cannot prevent sleep when the lid is closed (unless an external display and power are connected).
@MainActor
final class KeepAwake {
    enum Mode: Equatable {
        case off
        case until(Date)
        case indefinite
    }

    /// Power management calls; tests pass a fake.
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
    /// Keep the display on too (if off, only system sleep is prevented and the display may turn off).
    var keepDisplayOn: Bool { didSet { if oldValue != keepDisplayOn { apply(force: true) } } }
    /// Is "Keep awake while an agent works" on, and is an agent working now?
    var whileAgentsWork: Bool { didSet { apply() } }
    var agentsWorking = false { didSet { if oldValue != agentsWorking { apply() } } }

    /// Called when the time is up (for the drop and the notification).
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

    /// Restores an unfinished period when the app is opened again.
    func restore(now: Date = Date()) {
        guard let d = defaults else { return }
        if d.bool(forKey: "keepAwakeIndefinite") {
            start(nil)
        } else if let end = d.object(forKey: "keepAwakeUntil") as? Date, end > now {
            start(until: end)
        }
    }

    /// nil = indefinitely.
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

    /// Turns off if the time is up (called by the timer and by tests).
    func checkExpiry(now: Date = Date()) {
        guard case .until(let end) = mode, end <= now else { return }
        stop()
        onExpire?()
    }

    var isActive: Bool { mode != .off }
    /// Is the assertion held right now (turned on by hand or because an agent is working)?
    var isHolding: Bool { assertion != nil }

    func remaining(now: Date = Date()) -> TimeInterval? {
        if case .until(let end) = mode { return max(0, end.timeIntervalSince(now)) }
        return nil
    }

    /// For the menu: "3 h 12 min left", "indefinitely", "agent working"
    func statusText(now: Date = Date()) -> String? {
        switch mode {
        case .indefinite: return L("indefinitely", "süresiz")
        case .until:
            guard let r = remaining(now: now) else { return nil }
            let m = Int((r / 60).rounded(.up))
            if m < 60 { return L("\(m) min left", "\(m) dk kaldı") }
            return m % 60 == 0 ? L("\(m / 60) h left", "\(m / 60) sa kaldı") : L("\(m / 60) h \(m % 60) min left", "\(m / 60) sa \(m % 60) dk kaldı")
        case .off:
            return whileAgentsWork && agentsWorking ? L("agent working", "agent çalışıyor") : nil
        }
    }

    // MARK: - Internals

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
