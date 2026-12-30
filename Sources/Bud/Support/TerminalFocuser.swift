import AppKit

/// When the drop is clicked, brings the terminal or editor the agent runs in to the front.
/// The TERM_PROGRAM variable comes from the hook script.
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
        "tmux": [], // under tmux we cannot tell the real terminal; falls through to the list below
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
