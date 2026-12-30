import AppKit
import UserNotifications

/// Ses ve macOS bildirimleri.
/// Not: UNUserNotificationCenter yalnızca .app paketi olarak çalışırken kullanılabilir;
/// `swift run` ile çalışırken bildirimler atlanır, ses yine çalar.
@MainActor
enum Notifier {
    static var canUseSystemNotifications: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app")
    }

    static func requestAuthorizationIfNeeded() {
        guard canUseSystemNotifications else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func play(for kind: AgentEventKind) {
        let name: String
        switch kind {
        case .done, .info: name = "Glass"
        case .waiting: name = "Ping"
        case .error: name = "Basso"
        default: return
        }
        NSSound(named: NSSound.Name(name))?.play()
    }

    static func post(title: String, body: String) {
        guard canUseSystemNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

/// Basit kullanıcı ayarları.
enum Settings {
    private static let d = UserDefaults.standard

    static func register() {
        d.register(defaults: [
            "sound": true,
            "systemNotifications": false,
            "quietWhenTerminalFront": true,
            "showsText": true,
            "dropVisible": true,
            "pinLimits": false,
            "awakeKeepDisplay": true,
            "awakeWhileAgents": false,
            "limitReminders": true,
        ])
    }

    static var sound: Bool { get { d.bool(forKey: "sound") } set { d.set(newValue, forKey: "sound") } }
    static var systemNotifications: Bool { get { d.bool(forKey: "systemNotifications") } set { d.set(newValue, forKey: "systemNotifications") } }
    static var quietWhenTerminalFront: Bool { get { d.bool(forKey: "quietWhenTerminalFront") } set { d.set(newValue, forKey: "quietWhenTerminalFront") } }
    static var showsText: Bool { get { d.bool(forKey: "showsText") } set { d.set(newValue, forKey: "showsText") } }
    static var awakeKeepDisplay: Bool { get { d.bool(forKey: "awakeKeepDisplay") } set { d.set(newValue, forKey: "awakeKeepDisplay") } }
    static var awakeWhileAgents: Bool { get { d.bool(forKey: "awakeWhileAgents") } set { d.set(newValue, forKey: "awakeWhileAgents") } }
    static var solidMaterial: Bool { get { d.bool(forKey: "solidMaterial") } set { d.set(newValue, forKey: "solidMaterial") } }
    static var dockInsetRight: Double { get { d.double(forKey: "dockInsetRight") } set { d.set(newValue, forKey: "dockInsetRight") } }
    static var dockInsetHeight: Double { get { d.double(forKey: "dockInsetHeight") } set { d.set(newValue, forKey: "dockInsetHeight") } }
    static var pinLimits: Bool { get { d.bool(forKey: "pinLimits") } set { d.set(newValue, forKey: "pinLimits") } }
    static var limitReminders: Bool { get { d.bool(forKey: "limitReminders") } set { d.set(newValue, forKey: "limitReminders") } }
    static var dropVisible: Bool { get { d.bool(forKey: "dropVisible") } set { d.set(newValue, forKey: "dropVisible") } }
}
