import AppKit

/// The "Subscribe" window: topic, server, name and an optional access token.
@MainActor
enum NtfySubscribeDialog {
    struct Input {
        var server: String
        var topic: String
        var name: String?
        var token: String?
    }

    /// Asks until the input is valid; `nil` if cancelled.
    static func run(alreadySubscribed: (_ server: String, _ topic: String) -> Bool) -> Input? {
        let topic = field(L("topic or https://server/topic", "konu ya da https://sunucu/konu"))
        let server = field(NtfyAddress.defaultServer)
        server.stringValue = NtfyAddress.defaultServer
        let name = field(L("optional", "isteğe bağlı"))
        let token = NSSecureTextField(frame: topic.frame)
        token.placeholderString = L("only for protected topics (tk_…)", "yalnızca korumalı konular için (tk_…)")

        let rows: [(String, NSTextField)] = [(L("Topic", "Konu"), topic), (L("Server", "Sunucu"), server), (L("Name", "Ad"), name), (L("Token", "Anahtar"), token)]
        let grid = NSGridView(views: rows.map { [NSTextField(labelWithString: $0.0), $0.1] })
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        rows.forEach { $0.1.widthAnchor.constraint(equalToConstant: 260).isActive = true }
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)

        let hint = L("On ntfy.sh anyone who knows the topic name can read and send messages, so pick one that is hard to guess.", "ntfy.sh'te konu adını bilen herkes mesajları okuyabilir ve gönderebilir; tahmin edilmesi zor bir ad seç.")
        var problem: String?
        while true {
            let alert = NSAlert()
            alert.messageText = L("Subscribe to an ntfy topic", "ntfy konusuna abone ol")
            alert.informativeText = problem.map { "⚠️ \($0)" } ?? hint
            alert.accessoryView = grid
            alert.addButton(withTitle: L("Subscribe", "Abone ol"))
            alert.addButton(withTitle: L("Cancel", "Vazgeç"))
            alert.window.level = .floating
            alert.window.initialFirstResponder = topic
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            do {
                let a = try NtfyAddress.parse(server: server.stringValue, topic: topic.stringValue)
                if alreadySubscribed(a.server, a.topic) { problem = L("You are already subscribed to this topic.", "Bu konuya zaten abonesin."); continue }
                return Input(server: a.server, topic: a.topic, name: text(name), token: text(token))
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private static func field(_ placeholder: String) -> NSTextField {
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
        f.placeholderString = placeholder
        return f
    }

    private static func text(_ f: NSTextField) -> String? {
        let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    /// A menu bar app has no main menu; an invisible Edit menu makes ⌘V / ⌘C work in text fields.
    static func installEditMenu() {
        let edit = NSMenu(title: L("Edit", "Düzen"))
        edit.addItem(withTitle: L("Cut", "Kes"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Copy", "Kopyala"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Paste", "Yapıştır"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Select All", "Tümünü seç"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem()
        item.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem())      // the first item counts as the app menu
        main.addItem(item)
        NSApp.mainMenu = main
    }
}
