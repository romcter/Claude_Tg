#!/bin/bash
# Usage: bot.sh start|stop|restart|status|log
LEGACY_DIR="$HOME/.claude/telegram-bot"
# The bot runs from the app bundle this script lives in (Resources/bot); otherwise from the installed app.
SELF="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SELF/bot.py" ] && [ -f "$SELF/config.py" ]; then DIR="$SELF"
elif [ -f "$HOME/Applications/Claude_Tg.app/Contents/Resources/bot/bot.py" ]; then DIR="$HOME/Applications/Claude_Tg.app/Contents/Resources/bot"
else DIR="$LEGACY_DIR"; fi
BUNDLED="$DIR/../python/bin/python3"
XCODE=/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python
if [ -x "$BUNDLED" ]; then PY="$BUNDLED"; else PY="$XCODE"; fi
APP="${CCTB_HOME:-$HOME/Library/Application Support/Claude_Tg}"
mkdir -p "$APP"
PIDF="${CCTB_PID_FILE:-$APP/bot.pid}"
LOGF="${CCTB_LOG_FILE:-$APP/bot.log}"
# Transition: a bot started by an older version still has its pid/log in $DIR; keep controlling it.
if [ ! -f "$PIDF" ] && [ -f "$LEGACY_DIR/bot.pid" ] && kill -0 "$(cat "$LEGACY_DIR/bot.pid")" 2>/dev/null; then
  PIDF="$LEGACY_DIR/bot.pid"; LOGF="$LEGACY_DIR/bot.log"
fi
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
# A pid file survives reboots, so also check that the pid really is our bot (not an unrelated process).
alive() {
  [ -f "$PIDF" ] || return 1
  local pid; pid="$(cat "$PIDF")"
  kill -0 "$pid" 2>/dev/null && ps -p "$pid" -o command= 2>/dev/null | grep -q "bot\.py"
}
case "$1" in
  start)
    if alive; then echo "Бот вже працює (pid $(cat "$PIDF"))."; exit 0; fi
    nohup "$PY" -B -I "$DIR/bot.py" >> "$LOGF" 2>&1 &
    echo $! > "$PIDF"; sleep 2
    if alive; then echo "Бот запущено (pid $(cat "$PIDF"))."; else echo "Не вдалося запустити. Дивись: $0 log"; exit 1; fi ;;
  stop)
    if alive; then kill "$(cat "$PIDF")"; rm -f "$PIDF"; echo "Бот зупинено."; else echo "Бот не запущено."; rm -f "$PIDF"; fi ;;
  restart) "$0" stop; "$0" start ;;
  status) if alive; then echo "Працює (pid $(cat "$PIDF"))."; else echo "Не запущено."; fi ;;
  log) tail -30 "$LOGF" ;;
  *) echo "Використання: $0 start|stop|restart|status|log" ;;
esac
