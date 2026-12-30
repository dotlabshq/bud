import AppKit

/// "Abone ol" penceresi: konu, sunucu, ad ve isteğe bağlı erişim anahtarı.
@MainActor
enum NtfySubscribeDialog {
    struct Input {
        var server: String
        var topic: String
        var name: String?
        var token: String?
    }

    /// Geçerli bir giriş yapılana kadar sorar; vazgeçilirse `nil`.
    static func run(alreadySubscribed: (_ server: String, _ topic: String) -> Bool) -> Input? {
        let topic = field("konu ya da https://sunucu/konu")
        let server = field(NtfyAddress.defaultServer)
        server.stringValue = NtfyAddress.defaultServer
        let name = field("isteğe bağlı")
        let token = NSSecureTextField(frame: topic.frame)
        token.placeholderString = "yalnızca korumalı konular için (tk_…)"

        let rows: [(String, NSTextField)] = [("Konu", topic), ("Sunucu", server), ("Ad", name), ("Anahtar", token)]
        let grid = NSGridView(views: rows.map { [NSTextField(labelWithString: $0.0), $0.1] })
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        rows.forEach { $0.1.widthAnchor.constraint(equalToConstant: 260).isActive = true }
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)

        let hint = "ntfy.sh'te konu adını bilen herkes mesajları okuyabilir ve gönderebilir; tahmin edilmesi zor bir ad seç."
        var problem: String?
        while true {
            let alert = NSAlert()
            alert.messageText = "ntfy konusuna abone ol"
            alert.informativeText = problem.map { "⚠️ \($0)" } ?? hint
            alert.accessoryView = grid
            alert.addButton(withTitle: "Abone ol")
            alert.addButton(withTitle: "Vazgeç")
            alert.window.level = .floating
            alert.window.initialFirstResponder = topic
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            do {
                let a = try NtfyAddress.parse(server: server.stringValue, topic: topic.stringValue)
                if alreadySubscribed(a.server, a.topic) { problem = "Bu konuya zaten abonesin."; continue }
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

    /// Menü çubuğu uygulamasının ana menüsü yok; ⌘V / ⌘C metin alanlarında çalışsın diye görünmez bir Düzen menüsü.
    static func installEditMenu() {
        let edit = NSMenu(title: "Düzen")
        edit.addItem(withTitle: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tümünü seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem()
        item.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem())      // ilk öğe uygulama menüsü sayılır
        main.addItem(item)
        NSApp.mainMenu = main
    }
}
