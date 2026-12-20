#!/bin/bash
# Builds the app bundle (the bot code ships inside it) and refreshes the hook entry point.
# The project is the source of truth. Usage: deploy.sh [--restart]  (restart = relaunch the app and restart the bot)
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
for f in "$SRC"/bot/*.py; do python3 -I -m py_compile "$f"; done
bash -n "$SRC/bot/bot.sh"; bash -n "$SRC/hooks/telegram-notify.sh"
"$SRC/../menubar-app/build.sh"
HOOK_DST="$HOME/.claude/hooks/telegram-notify.sh"
if ! cmp -s "$SRC/hooks/telegram-notify.sh" "$HOOK_DST"; then
  BK="$HOME/Library/Application Support/Claude_Tg/backups/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$BK" "$(dirname "$HOOK_DST")"; [ -f "$HOOK_DST" ] && cp "$HOOK_DST" "$BK/telegram-notify.sh"
  cp "$SRC/hooks/telegram-notify.sh" "$HOOK_DST"; chmod +x "$HOOK_DST"; echo "Хук оновлено (копія: $BK)"
fi
if [ "${1:-}" = "--restart" ]; then
  "$HOME/Applications/Claude_Tg.app/Contents/Resources/bot/bot.sh" restart
  pkill -x Claude_Tg 2>/dev/null || true; sleep 1; open "$HOME/Applications/Claude_Tg.app"
else echo "Бот і додаток не перезапущено (потрібен --restart)."; fi
