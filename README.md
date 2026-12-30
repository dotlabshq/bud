<p align="center"><img src="Resources/AppIcon-1024.png" width="128" alt="Bud app icon"></p>
<h1 align="center">Bud</h1>
<p align="center"><b>It grows out of your Dock.</b><br>
A drop of glass that buds off the macOS Dock while Claude Code is working,<br>and melts back in when it is done. It also tells you when Codex finishes a turn.</p>
<p align="center"><b>English</b> · <a href="README.tr.md">Türkçe</a></p>

![Bud buds off the Dock, shows limits, asks for permission and melts back in](docs/images/bud.gif)

When nothing is running there is nothing on your screen. When Claude Code starts working, a drop pulls away from the edge of the Dock.
The liquid inside is how much of your 5-hour Claude limit is used.

Native Swift (AppKit + SwiftUI), no dependencies, no accounts, no telemetry.
The interface is in English and Turkish (**Settings › Language**).

## What it shows

| | |
| --- | --- |
| ![Drop with three droplets](docs/images/working.png) | **Working.** One drop for the first session, up to three droplets for the others. |
| ![Usage percentages](docs/images/limits.png) | **Hover.** 5-hour and weekly usage. |
| ![Waiting message](docs/images/waiting.png) | **Waiting.** Which session needs you. Click to bring its app to the front. |
| ![Command with approve and deny buttons](docs/images/permission.png) | **Permission.** Approve or deny a command right there. Off by default, see [below](#answering-permission-requests). |
| ![Check mark](docs/images/done.png) | **Done.** A check, then the project, how long it took and the first sentence of the answer. |
| ![Red outlined error message](docs/images/error.png) | **Error.** A cross and a red outline, for example when a limit is hit. |

Right-click the drop, or use the menu bar icon, for everything else:

- **Sessions.** All open Claude Code sessions, including ones started before Bud.
- **Limits.** 5-hour, weekly and per-model usage with reset times, and alerts at 80, 90 and 100%.
- **ntfy.** Subscribe to any number of [ntfy](https://ntfy.sh) topics on any servers; messages appear in the drop.
- **Keep awake.** For 1, 4 or 8 hours, indefinitely, or only while Claude Code is working.

## Install

Bud needs a Mac with Apple silicon and macOS 14 or later. It has only been tested on macOS 27.

### Download

1. Get `Bud-<version>.zip` from the [latest release](https://github.com/dotlabshq/bud/releases/latest), unzip it and move **Bud** to Applications.
2. The build is not signed with an Apple Developer ID, so macOS blocks it the first time. Try to open it once, then go to
   **System Settings › Privacy & Security** and click **Open Anyway**.

If you would rather not run an unsigned app, build it yourself:

### Build from source

This needs the macOS 26 SDK or later (Xcode 26, or its Command Line Tools).

```bash
git clone https://github.com/dotlabshq/bud.git && cd bud
make install      # builds, copies to /Applications and opens it
```

On first launch Bud offers to add hooks to Claude Code and Codex. Your settings files are backed up to `~/.bud/backups/`
and your existing hooks are kept. You can undo it from **Settings › Connections**.

Bud needs no Accessibility or Screen Recording permission.

## Answering permission requests

Turn on **Settings › Connections › Answer permissions from the drop** to answer Claude Code's permission prompts from the drop.
Claude keeps asking in its own window too; whichever you answer first counts.

- The ✓ only appears when the **whole** command is visible in the drop. Commands that are too long, span several lines or
  contain hidden characters, file edits and MCP calls get an **Open** button that takes you to Claude instead.
- Bud never approves anything by itself, never changes a command and never adds a permanent rule.
- If Bud is closed, or you do not answer within 55 seconds, the question simply stays in Claude.
- Requests travel over a Unix socket that only your user can open. Commands are never written to disk or logs.

## Send your own events

```bash
~/.bud/hook.sh custom '{"kind":"done","title":"Tests","message":"212 passed"}'
~/.bud/hook.sh custom '{"kind":"error","title":"Deploy","message":"staging failed"}'
```

`kind` is `working`, `waiting`, `done`, `error` or `info`.

If you already use Codex's `notify` setting, Bud leaves it alone. Call both from a small wrapper script:

```bash
#!/bin/bash
~/.bud/hook.sh codex "$1"
your-existing-program "$1"
```

## How it works

```
Claude Code hooks, Codex notify ─► ~/.bud/hook.sh ─► 127.0.0.1 (EventServer) ─┐
Claude Code permission prompts ──► ~/.bud/permission.sh ─► Unix socket ───────┤
~/.claude/sessions/*.json ───────► ClaudeSessionWatcher ──────────────────────┤
claude -p /usage, statusline ────► limits ────────────────────────────────────┤
ntfy servers ────────────────────► NtfyClient ────────────────────────────────┤
                                                                              ▼
      DropDirector (what to show) ─► DropEngine (motion) ─► LiquidShape (glass) ─► OverlayPanel
```

- The event server listens on `127.0.0.1` only and requires the key in `~/.bud/token`.
- Usage comes from Claude Code's own `/usage` command. Bud never reads your credentials.
- Bud itself only connects to the ntfy servers you subscribe to. Reading usage runs `claude`, which talks to Anthropic as usual.
- The Dock's position comes from an undocumented macOS call (`CoreDockGetRect`), so Bud cannot be on the App Store.
  If Apple removes it, or the Dock is hidden or on a side, the drop rises from the bottom right corner instead.

## Development

```bash
make run                   # run without packaging
swift test                 # tests
scripts/render-media.sh    # regenerate the images above
```

The look and motion are specified in [`design/`](design/SPEC.md). `design/reference/reference.html` runs in a browser, and the
engine is tested tick by tick against `golden.json`, so please do not tune its constants.

Hold **⌥** while opening the menu for a **Developer** submenu with every state, slow motion and alignment tools.

## Troubleshooting

- **No reaction:** `curl http://127.0.0.1:$(cat ~/.bud/port)/health` should print `ok`. If it does, start a new agent session.
- **No limits:** the `claude` command must be installed and signed in with a subscription.
- **The drop does not meet the Dock:** ⌥-open the menu and use **Developer › Show alignment** and the items below it.
- **"Bud cannot be opened" on another Mac:** builds are ad-hoc signed. Allow it in System Settings › Privacy & Security, or build it there.
- **Uninstall:** turn everything off in **Settings › Connections**, quit Bud, delete the app and `~/.bud`.

## Known gaps

- Codex only reports finished turns, so the drop does not appear while Codex works, and its limit, waiting state and permission prompts are not shown.
- Light mode and Dock sizes other than the default have not been checked closely.

## License

[MIT](LICENSE). Bud is an independent project and is not affiliated with Anthropic, OpenAI or Apple.
