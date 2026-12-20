#!/bin/bash
# Usage: bot.sh start|stop|restart|status|log
DIR="$HOME/.claude/telegram-bot"
BUNDLED="$HOME/Applications/Claude Telegram.app/Contents/Resources/python/bin/python3"
XCODE=/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python
if [ -x "$BUNDLED" ]; then PY="$BUNDLED"; else PY="$XCODE"; fi
APP="${CCTB_HOME:-$HOME/Library/Application Support/Claude Telegram}"
mkdir -p "$APP"
PIDF="${CCTB_PID_FILE:-$APP/bot.pid}"
LOGF="${CCTB_LOG_FILE:-$APP/bot.log}"
# Transition: a bot started by an older version still has its pid/log in $DIR; keep controlling it.
if [ ! -f "$PIDF" ] && [ -f "$DIR/bot.pid" ] && kill -0 "$(cat "$DIR/bot.pid")" 2>/dev/null; then
  PIDF="$DIR/bot.pid"; LOGF="$DIR/bot.log"
fi
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
alive() { [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null; }
case "$1" in
  start)
    if alive; then echo "Бот вже працює (pid $(cat "$PIDF"))."; exit 0; fi
    nohup "$PY" -I "$DIR/bot.py" >> "$LOGF" 2>&1 &
    echo $! > "$PIDF"; sleep 2
    if alive; then echo "Бот запущено (pid $(cat "$PIDF"))."; else echo "Не вдалося запустити. Дивись: $0 log"; exit 1; fi ;;
  stop)
    if alive; then kill "$(cat "$PIDF")"; rm -f "$PIDF"; echo "Бот зупинено."; else echo "Бот не запущено."; rm -f "$PIDF"; fi ;;
  restart) "$0" stop; "$0" start ;;
  status) if alive; then echo "Працює (pid $(cat "$PIDF"))."; else echo "Не запущено."; fi ;;
  log) tail -30 "$LOGF" ;;
  *) echo "Використання: $0 start|stop|restart|status|log" ;;
esac
