#!/bin/bash
# Sends a fake event to the running Bud, to try the animations without hooks.
# Usage:
#   scripts/send-test-event.sh claude Stop          [project-folder]
#   scripts/send-test-event.sh claude Notification  [project-folder]
#   scripts/send-test-event.sh claude UserPromptSubmit
#   scripts/send-test-event.sh codex                (turn finished)
#   scripts/send-test-event.sh custom done "CI" "Build passed"
set -euo pipefail
HOOK="$HOME/.bud/hook.sh"
[ -x "$HOOK" ] || { echo "Open Bud once first (it creates the hook script)."; exit 1; }

SRC="${1:-claude}"
case "$SRC" in
  claude)
    EVENT="${2:-Stop}"
    CWD="${3:-$PWD}"
    MSG=""
    [ "$EVENT" = "Notification" ] && MSG=', "message": "Claude needs your permission to use Bash"'
    printf '{"hook_event_name":"%s","session_id":"test-%s","cwd":"%s"%s}' \
      "$EVENT" "$(basename "$CWD")" "$CWD" "$MSG" | "$HOOK" claude
    ;;
  codex)
    "$HOOK" codex "{\"type\":\"agent-turn-complete\",\"turn-id\":\"1\",\"cwd\":\"$PWD\",\"last-assistant-message\":\"Refactoring finished\"}"
    ;;
  custom)
    KIND="${2:-done}"; TITLE="${3:-CI}"; MESSAGE="${4:-}"
    "$HOOK" custom "{\"kind\":\"$KIND\",\"title\":\"$TITLE\",\"message\":\"$MESSAGE\",\"id\":\"$TITLE\"}"
    ;;
  *) echo "Unknown source: $SRC"; exit 1 ;;
esac
echo "Sent."
