#!/bin/bash
# Çalışan Bud'a sahte olay gönderir. Hook kurmadan animasyonları denemek için.
# Kullanım:
#   scripts/send-test-event.sh claude Stop          [proje-klasörü]
#   scripts/send-test-event.sh claude Notification  [proje-klasörü]
#   scripts/send-test-event.sh claude UserPromptSubmit
#   scripts/send-test-event.sh codex                (tur bitti)
#   scripts/send-test-event.sh custom done "CI" "Derleme geçti"
set -euo pipefail
HOOK="$HOME/.bud/hook.sh"
[ -x "$HOOK" ] || { echo "Önce Bud'u bir kez açın (hook betiği oluşturulur)."; exit 1; }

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
    "$HOOK" codex "{\"type\":\"agent-turn-complete\",\"turn-id\":\"1\",\"cwd\":\"$PWD\",\"last-assistant-message\":\"Refaktör tamamlandı\"}"
    ;;
  custom)
    KIND="${2:-done}"; TITLE="${3:-CI}"; MESSAGE="${4:-}"
    "$HOOK" custom "{\"kind\":\"$KIND\",\"title\":\"$TITLE\",\"message\":\"$MESSAGE\",\"id\":\"$TITLE\"}"
    ;;
  *) echo "Bilinmeyen kaynak: $SRC"; exit 1 ;;
esac
echo "Gönderildi."
