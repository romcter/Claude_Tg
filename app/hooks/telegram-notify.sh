#!/bin/bash
# Stable entry point referenced from ~/.claude/settings.json; the code lives in the app bundle.
# A hook must never block Claude Code (exit 2 = block): if the bundle is missing, exit quietly.
for APPDIR in "${CCTB_APP:-}" "$HOME/Applications/Claude_Tg.app" "/Applications/Claude_Tg.app"; do
  [ -n "$APPDIR" ] && [ -f "$APPDIR/Contents/Resources/bot/notify.py" ] && { RES="$APPDIR/Contents/Resources"; break; }
done
[ -n "$RES" ] || exit 0
PY="$RES/python/bin/python3"
[ -x "$PY" ] || PY=/usr/bin/python3
"$PY" -B -I "$RES/bot/notify.py" "$@"
rc=$?
[ "$rc" -eq 2 ] && exit 1
exit "$rc"
