import Foundation

/// Uygulamanın diskte kullandığı yollar ve küçük ayar dosyaları.
/// Hook betiği, token ve port dosyası ~/.bud altında durur.
enum AppPaths {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static var supportDir: URL { home.appendingPathComponent(".bud", isDirectory: true) }
    static var hookScript: URL { supportDir.appendingPathComponent("hook.sh") }
    static var tokenFile: URL { supportDir.appendingPathComponent("token") }
    static var permissionScript: URL { supportDir.appendingPathComponent("permission.sh") }
    static var permissionSocket: URL { supportDir.appendingPathComponent("permission.sock") }
    static var portFile: URL { supportDir.appendingPathComponent("port") }
    static var backupsDir: URL { supportDir.appendingPathComponent("backups", isDirectory: true) }

    static var statuslineScript: URL { supportDir.appendingPathComponent("statusline.sh") }
    /// Kullanıcının bizden önceki statusLine ayarı (geri yüklemek için) ve onun komutu (sarmalamak için).
    static var statuslineOriginalJSON: URL { supportDir.appendingPathComponent("statusline.orig.json") }
    static var statuslineOriginalCommand: URL { supportDir.appendingPathComponent("statusline.orig") }

    static var claudeSettings: URL { home.appendingPathComponent(".claude/settings.json") }
    static var claudeSessionsDir: URL { home.appendingPathComponent(".claude/sessions", isDirectory: true) }
    static var codexConfig: URL { home.appendingPathComponent(".codex/config.toml") }

    static func ensureSupportDir() {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDir.path)
    }

    /// Yerel dinleyiciye gelen isteklerin bizim hook'umuzdan geldiğini doğrulamak için gizli anahtar.
    static func loadOrCreateToken() -> String {
        ensureSupportDir()
        if let existing = try? String(contentsOf: tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            return existing
        }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try? token.write(to: tokenFile, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)
        return token
    }

    static func writePort(_ port: UInt16) {
        ensureSupportDir()
        try? String(port).write(to: portFile, atomically: true, encoding: .utf8)
    }

    /// Bir dosyayı değiştirmeden önce zaman damgalı yedeğini alır.
    @discardableResult
    static func backup(_ url: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        ensureSupportDir()
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dest = backupsDir.appendingPathComponent("\(url.lastPathComponent).\(stamp).bak")
        try? FileManager.default.copyItem(at: url, to: dest)
        return dest
    }
}
