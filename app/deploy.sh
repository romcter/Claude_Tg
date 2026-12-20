#!/bin/bash
# Deploys the bot from this project into the runtime dir (~/.claude/telegram-bot).
# The project is the source of truth; the runtime dir is a generated copy (macOS protects ~/Documents,
# so the live bot and Claude Code hooks must not read code from there).
# Usage: deploy.sh [--restart]   (without --restart only shows what would change unless nothing differs)
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
DST="${CCTB_BOT_DIR:-$HOME/.claude/telegram-bot}"
HOOK_DST="$HOME/.claude/hooks/telegram-notify.sh"
BK="$HOME/Library/Application Support/Claude Telegram/backups/$(date +%Y%m%d-%H%M%S)"
FILES="accounts.py bot.py common.py config.py limits.py msgstore.py notify.py stats.py usage_api.py hooks.settings.json bot.sh"

# 1. syntax check before touching anything
for f in $FILES; do case "$f" in *.py) python3 -I -m py_compile "$SRC/bot/$f" ;; esac; done
bash -n "$SRC/bot/bot.sh"; bash -n "$SRC/hooks/telegram-notify.sh"

# 2. what differs
changed=""
for f in $FILES; do cmp -s "$SRC/bot/$f" "$DST/$f" || changed="$changed $f"; done
cmp -s "$SRC/hooks/telegram-notify.sh" "$HOOK_DST" || changed="$changed telegram-notify.sh"
if [ -z "$changed" ]; then echo "Без змін: розгорнуте збігається з проєктом."; exit 0; fi
echo "Зміняться:$changed"

# 3. backup, copy
mkdir -p "$BK"
for f in $FILES; do [ -f "$DST/$f" ] && cp "$DST/$f" "$BK/$f"; done
[ -f "$HOOK_DST" ] && cp "$HOOK_DST" "$BK/telegram-notify.sh"
for f in $FILES; do cp "$SRC/bot/$f" "$DST/$f"; done
cp "$SRC/hooks/telegram-notify.sh" "$HOOK_DST"; chmod +x "$HOOK_DST" "$DST/bot.sh"
echo "Резервна копія: $BK"

# 4. restart only on request
if [ "${1:-}" = "--restart" ]; then "$DST/bot.sh" restart; else echo "Бот не перезапущено (потрібен --restart)."; fi
