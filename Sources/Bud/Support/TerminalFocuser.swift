import AppKit

/// Damlaya tıklanınca, agent'ın çalıştığı terminal ya da editör uygulamasını öne getirir.
/// TERM_PROGRAM değişkeni hook betiğinden gelir.
enum TerminalFocuser {
    static let bundleIds: [String: [String]] = [
        "iTerm.app": ["com.googlecode.iterm2"],
        "Apple_Terminal": ["com.apple.Terminal"],
        "vscode": ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.microsoft.VSCodeInsiders"],
        "WarpTerminal": ["dev.warp.Warp-Stable", "dev.warp.Warp"],
        "ghostty": ["com.mitchellh.ghostty"],
        "WezTerm": ["com.github.wez.wezterm"],
        "Hyper": ["co.zeit.hyper"],
        "zed": ["dev.zed.Zed"],
        "claude-desktop": ["com.anthropic.claudefordesktop"],
        "tmux": [], // tmux altında gerçek terminali bilemiyoruz; aşağıdaki yedeğe düşer
    ]

    static let fallbackIds = ["com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
                              "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.apple.Terminal"]

    @MainActor
    static func focus(_ session: AgentSession) {
        let candidates = (session.termProgram.flatMap { bundleIds[$0] } ?? []) + fallbackIds
        for id in candidates {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                app.activate()
                return
            }
        }
    }
}
