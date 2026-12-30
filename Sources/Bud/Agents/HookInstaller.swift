import Foundation

/// Claude Code ve Codex'e "olay olunca Bud'a haber ver" ayarını ekler / kaldırır.
/// Her değişiklikten önce ilgili dosyanın yedeği ~/.bud/backups altına alınır.
enum HookInstaller {
    /// Hook komutlarını tanımak için kullandığımız işaret.
    static let marker = ".bud/hook.sh"

    /// Claude Code'da dinlediğimiz olaylar.
    /// İsterseniz "PreToolUse"/"PostToolUse" da ekleyebilirsiniz; çok sık tetiklenir ama "çalışıyor" durumunu canlı tutar.
    static let claudeEvents = ["SessionStart", "UserPromptSubmit", "Notification", "Stop", "StopFailure", "SessionEnd"]

    enum Result {
        case installed(String)
        case alreadyInstalled
        case skipped(String)
        case failed(String)

        var message: String {
            switch self {
            case .installed(let m): return m
            case .alreadyInstalled: return "Zaten kurulu."
            case .skipped(let m): return m
            case .failed(let m): return "Hata: \(m)"
            }
        }
    }

    // MARK: - Hook betiği

    /// ~/.bud/hook.sh dosyasını yazar. Claude JSON'u stdin'den, Codex ise son argüman olarak verir.
    static func writeHookScript() throws {
        AppPaths.ensureSupportDir()
        let script = #"""
        #!/bin/bash
        # Bud hook betiği. Claude Code ve Codex olaylarını yerel Bud uygulamasına iletir.
        # Kullanım: hook.sh <claude|codex|custom> [json]
        SRC="${1:-custom}"
        shift
        if [ -n "$1" ]; then
          PAYLOAD="$1"
        else
          PAYLOAD="$(cat)"
        fi
        DIR="$HOME/.bud"
        TOKEN="$(cat "$DIR/token" 2>/dev/null)"
        PORT="$(cat "$DIR/port" 2>/dev/null || echo 47823)"
        curl -s --max-time 1 -X POST "http://127.0.0.1:${PORT}/event/${SRC}" \
          -H "Content-Type: application/json" \
          -H "X-Bud-Token: ${TOKEN}" \
          -H "X-Cwd: ${PWD}" \
          -H "X-Term-Program: ${TERM_PROGRAM:-}" \
          --data-binary "$PAYLOAD" >/dev/null 2>&1 || true
        exit 0
        """#
        try script.write(to: AppPaths.hookScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: AppPaths.hookScript.path)
    }

    static var hookPath: String { AppPaths.hookScript.path }

    // MARK: - Statusline betiği (Claude limitleri)

    static let statuslineMarker = ".bud/statusline.sh"

    /// ~/.bud/statusline.sh: Claude Code'un statusline JSON'unu Bud'a iletir.
    /// Kullanıcının önceki statusline komutu varsa onu aynı girdiyle çalıştırıp çıktısını aynen gösterir;
    /// yoksa Bud'un döndürdüğü kısa satırı ("Opus · 5s %23 · hafta %95") gösterir.
    static func writeStatuslineScript() throws {
        AppPaths.ensureSupportDir()
        let script = #"""
        #!/bin/bash
        # Bud statusline betiği. Claude Code limitlerini yerel Bud uygulamasına iletir.
        INPUT="$(cat)"
        DIR="$HOME/.bud"
        TOKEN="$(cat "$DIR/token" 2>/dev/null)"
        PORT="$(cat "$DIR/port" 2>/dev/null || echo 47823)"
        send() {
          curl -s --max-time "$1" -X POST "http://127.0.0.1:${PORT}/limits/claude"             -H "Content-Type: application/json"             -H "X-Bud-Token: ${TOKEN}"             --data-binary "$INPUT" 2>/dev/null
        }
        if [ -s "$DIR/statusline.orig" ]; then
          ( send 1 >/dev/null 2>&1 & )
          printf '%s' "$INPUT" | /bin/bash -c "$(cat "$DIR/statusline.orig")"
        else
          send 0.5
        fi
        exit 0
        """#
        try script.write(to: AppPaths.statuslineScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: AppPaths.statuslineScript.path)
    }

    static func isStatuslineInstalled() -> Bool {
        guard let file = try? readJSONObject(AppPaths.claudeSettings) else { return false }
        return file.root["statusLine"]?["command"]?.stringValue?.contains(statuslineMarker) == true
    }

    static func installStatusline() -> Result {
        do {
            try writeStatuslineScript()
            let url = AppPaths.claudeSettings
            var file = try readJSONObject(url)
            let current = file.root["statusLine"]
            if current?["command"]?.stringValue?.contains(statuslineMarker) == true { return .alreadyInstalled }

            // Önceki ayarı sakla: kaldırınca geri yüklenir, komutu da sarmalanarak çalışmaya devam eder
            let fm = FileManager.default
            try? fm.removeItem(at: AppPaths.statuslineOriginalJSON)
            try? fm.removeItem(at: AppPaths.statuslineOriginalCommand)
            if let current {
                try Data((current.serialized() + "\n").utf8).write(to: AppPaths.statuslineOriginalJSON, options: .atomic)
                if let cmd = current["command"]?.stringValue, !cmd.isEmpty {
                    try cmd.write(to: AppPaths.statuslineOriginalCommand, atomically: true, encoding: .utf8)
                }
            }

            var mine: JSONValue = .object([
                .init(key: "type", value: .string("command")),
                .init(key: "command", value: .string("\"\(AppPaths.statuslineScript.path)\"")),
            ])
            if let padding = current?["padding"] { mine["padding"] = padding }
            file.root["statusLine"] = mine
            AppPaths.backup(url)
            try writeJSONObject(file, to: url)
            let note = current == nil ? "" : " Önceki statusline komutun aynen çalışmaya devam eder."
            return .installed("Claude limitleri bağlandı. Açık oturumlarda bir sonraki yanıtla birlikte gelmeye başlar.\(note)")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func uninstallStatusline() -> Result {
        do {
            let url = AppPaths.claudeSettings
            var file = try readJSONObject(url)
            guard file.root["statusLine"]?["command"]?.stringValue?.contains(statuslineMarker) == true else {
                return .skipped("Bud statusline ayarı bulunamadı.")
            }
            if let data = try? Data(contentsOf: AppPaths.statuslineOriginalJSON),
               let original = try? JSONValue.parse(data) {
                file.root["statusLine"] = original
            } else {
                file.root["statusLine"] = nil
            }
            AppPaths.backup(url)
            try writeJSONObject(file, to: url)
            try? FileManager.default.removeItem(at: AppPaths.statuslineOriginalJSON)
            try? FileManager.default.removeItem(at: AppPaths.statuslineOriginalCommand)
            return .installed("Claude limit bağlantısı kaldırıldı; önceki statusline ayarın geri yüklendi.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - Claude Code (~/.claude/settings.json)

    static func isClaudeInstalled() -> Bool {
        guard let data = try? Data(contentsOf: AppPaths.claudeSettings),
              let text = String(data: data, encoding: .utf8) else { return false }
        return text.contains(marker)
    }

    static func installClaude() -> Result {
        do {
            try writeHookScript()
            let url = AppPaths.claudeSettings
            let file = try readJSONObject(url)
            let merged = ClaudeSettingsMerger.addHooks(to: file.root, command: "\"\(hookPath)\" claude", events: claudeEvents)
            if !merged.changed { return .alreadyInstalled }
            AppPaths.backup(url)
            var out = file; out.root = merged.settings
            try writeJSONObject(out, to: url)
            return .installed("Claude Code hook'ları eklendi. Yeni açılan Claude oturumlarında etkin olur.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func uninstallClaude() -> Result {
        do {
            let url = AppPaths.claudeSettings
            guard FileManager.default.fileExists(atPath: url.path) else { return .skipped("settings.json yok.") }
            let file = try readJSONObject(url)
            let cleaned = ClaudeSettingsMerger.removeHooks(from: file.root, marker: marker)
            if !cleaned.changed { return .skipped("Kaldırılacak hook bulunamadı.") }
            AppPaths.backup(url)
            var out = file; out.root = cleaned.settings
            try writeJSONObject(out, to: url)
            return .installed("Claude Code hook'ları kaldırıldı.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Bağlantı zaten kuruluysa yeni sürümle gelen durum olaylarını ekler (izin yanıtını değil).
    static func refreshClaude() {
        if isClaudeInstalled() { _ = installClaude() }
    }

    // MARK: - İzinleri damladan yanıtlama

    static let permissionMarker = ".bud/permission.sh"
    private static let permissionTimeout = 60

    /// Bud kapalıysa, yanıt gelmezse ya da bir hata olursa çıktı vermeden 0 ile biter: soru Claude'da kalır.
    static let permissionScriptText = #"""
    #!/bin/bash
    # Bud izin betiği. İzin isteğini Bud'a iletir, kullanıcının ✓ / ✕ yanıtını Claude Code'a döner.
    SOCK="$HOME/.bud/permission.sock"
    [ -S "$SOCK" ] && [ -O "$SOCK" ] || exit 0
    curl -s --fail --unix-socket "$SOCK" --connect-timeout 0.3 --max-time 55 \
      -X POST http://bud/permission -H "Content-Type: application/json" --data-binary @- 2>/dev/null
    exit 0
    """#

    static func writePermissionScript() throws {
        AppPaths.ensureSupportDir()
        try permissionScriptText.write(to: AppPaths.permissionScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: AppPaths.permissionScript.path)
    }

    static func isPermissionInstalled() -> Bool {
        (try? String(contentsOf: AppPaths.claudeSettings, encoding: .utf8))?.contains(permissionMarker) == true
    }

    static func installPermission() -> Result {
        do {
            try writePermissionScript()
            let url = AppPaths.claudeSettings
            var file = try readJSONObject(url)
            let merged = ClaudeSettingsMerger.addHooks(to: file.root, command: "\"\(AppPaths.permissionScript.path)\"",
                                                       events: ["PermissionRequest"], marker: permissionMarker, timeout: permissionTimeout)
            if !merged.changed { return .alreadyInstalled }
            AppPaths.backup(url)
            file.root = merged.settings
            try writeJSONObject(file, to: url)
            return .installed("İzin istekleri artık damlada da görünecek. ✓ onaylar, ✕ reddeder; yanıt vermezsen soru Claude'da kalır.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func uninstallPermission() -> Result {
        do {
            let url = AppPaths.claudeSettings
            var file = try readJSONObject(url)
            let cleaned = ClaudeSettingsMerger.removeHooks(from: file.root, marker: permissionMarker)
            if !cleaned.changed { return .skipped("Kaldırılacak bir şey bulunamadı.") }
            AppPaths.backup(url)
            file.root = cleaned.settings
            try writeJSONObject(file, to: url)
            return .installed("İzinler yalnızca Claude'da sorulacak.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - Codex (~/.codex/config.toml)

    static func isCodexInstalled() -> Bool {
        guard let text = try? String(contentsOf: AppPaths.codexConfig, encoding: .utf8) else { return false }
        return text.contains(marker)
    }

    static func installCodex() -> Result {
        do {
            try writeHookScript()
            let url = AppPaths.codexConfig
            let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            switch CodexConfigEditor.addNotify(to: existing, hookPath: hookPath, marker: marker) {
            case .unchanged:
                return .alreadyInstalled
            case .conflict:
                return .skipped("config.toml içinde zaten başka bir `notify` ayarı var. Üzerine yazmadım; README'deki adımlarla birleştirebilirsiniz.")
            case .updated(let text):
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                AppPaths.backup(url)
                try text.write(to: url, atomically: true, encoding: .utf8)
                return .installed("Codex notify ayarı eklendi. Yeni açılan Codex oturumlarında etkin olur.")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func uninstallCodex() -> Result {
        do {
            let url = AppPaths.codexConfig
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return .skipped("config.toml yok.") }
            let cleaned = CodexConfigEditor.removeNotify(from: text, marker: marker)
            if cleaned == text { return .skipped("Kaldırılacak ayar bulunamadı.") }
            AppPaths.backup(url)
            try cleaned.write(to: url, atomically: true, encoding: .utf8)
            return .installed("Codex notify ayarı kaldırıldı.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - JSON yardımcıları

    /// settings.json'u anahtar sırasını koruyarak okur. Dosya yoksa ya da boşsa boş nesne döner.
    struct JSONFile {
        var root: JSONValue
        var trailingNewline = true
        var keySeparator = ": "
    }

    static func readJSONObject(_ url: URL) throws -> JSONFile {
        guard FileManager.default.fileExists(atPath: url.path) else { return JSONFile(root: .object([])) }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ [0x20, 0x0A, 0x0D, 0x09].contains($0) }) { return JSONFile(root: .object([])) }
        let (root, sep) = try JSONValue.parseWithStyle(data)
        guard root.members != nil else {
            throw NSError(domain: "Bud", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "\(url.lastPathComponent) beklenen JSON nesnesi değil."])
        }
        return JSONFile(root: root, trailingNewline: data.last == 0x0A, keySeparator: sep)
    }

    /// 2 boşluk girintiyle yazar; dosyanın anahtar ayıracı ve sondaki satır sonu korunur.
    static func writeJSONObject(_ file: JSONFile, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = file.root.serialized(keySeparator: file.keySeparator) + (file.trailingNewline ? "\n" : "")
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}

/// settings.json içindeki "hooks" bölümünü, kullanıcının mevcut hook'larına ve anahtar sırasına dokunmadan düzenler.
/// Biçim: { "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "..." } ] } ] } }
enum ClaudeSettingsMerger {
    private static func isOurs(_ hook: JSONValue, marker: String) -> Bool {
        hook["command"]?.stringValue?.contains(marker) == true
    }

    static func addHooks(to settings: JSONValue, command: String, events: [String],
                         marker: String = HookInstaller.marker, timeout: Int = 5) -> (settings: JSONValue, changed: Bool) {
        var root = settings
        var hooks = root["hooks"].flatMap { $0.members != nil ? $0 : nil } ?? .object([])
        var changed = false
        for event in events {
            var groups = hooks[event]?.elements ?? []
            let exists = groups.contains { group in
                (group["hooks"]?.elements ?? []).contains { isOurs($0, marker: marker) }
            }
            if exists { continue }
            let hook: JSONValue = .object([
                .init(key: "type", value: .string("command")),
                .init(key: "command", value: .string(command)),
                .init(key: "timeout", value: .number("\(timeout)")),
            ])
            groups.append(.object([.init(key: "hooks", value: .array([hook]))]))
            hooks[event] = .array(groups)
            changed = true
        }
        if changed { root["hooks"] = hooks }
        return (root, changed)
    }

    static func removeHooks(from settings: JSONValue, marker: String) -> (settings: JSONValue, changed: Bool) {
        var root = settings
        guard var hooks = root["hooks"], let events = hooks.members else { return (settings, false) }
        var changed = false
        for member in events {
            guard let groups = member.value.elements else { continue }
            var newGroups: [JSONValue] = []
            for var group in groups {
                guard let inner = group["hooks"]?.elements else { newGroups.append(group); continue }
                let kept = inner.filter { !isOurs($0, marker: marker) }
                if kept.count != inner.count { changed = true }
                if kept.isEmpty && !inner.isEmpty { continue }
                group["hooks"] = .array(kept)
                newGroups.append(group)
            }
            hooks[member.key] = newGroups.isEmpty ? nil : .array(newGroups)
        }
        guard changed else { return (settings, false) }
        root["hooks"] = hooks.members?.isEmpty == true ? nil : hooks
        return (root, true)
    }
}

/// config.toml'a üst düzey `notify = [...]` satırı ekler.
/// TOML'da üst düzey anahtarlar ilk [tablo] başlığından önce gelmeli; bu yüzden en başa ekliyoruz.
enum CodexConfigEditor {
    enum Outcome: Equatable {
        case updated(String)
        case unchanged
        case conflict
    }

    static func addNotify(to text: String, hookPath: String, marker: String) -> Outcome {
        if text.contains(marker) { return .unchanged }
        // Üst düzeyde (ilk tablo başlığından önce) başka bir notify var mı?
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") { break }
            if t.hasPrefix("notify") && t.dropFirst("notify".count).trimmingCharacters(in: .whitespaces).hasPrefix("=") {
                return .conflict
            }
        }
        let escaped = hookPath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let line = "notify = [\"\(escaped)\", \"codex\"] # Bud"
        return .updated(line + "\n" + text)
    }

    static func removeNotify(from text: String, marker: String) -> String {
        text.components(separatedBy: "\n")
            .filter { !($0.contains(marker) && $0.trimmingCharacters(in: .whitespaces).hasPrefix("notify")) }
            .joined(separator: "\n")
    }
}
