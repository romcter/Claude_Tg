#!/bin/bash
PY="$HOME/Applications/Claude Telegram.app/Contents/Resources/python/bin/python3"
[ -x "$PY" ] || PY=/usr/bin/python3
exec "$PY" -I "$HOME/.claude/telegram-bot/notify.py" "$@"
