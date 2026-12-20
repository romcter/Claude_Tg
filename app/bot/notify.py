import json, os, re, signal, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import *
import msgstore

MIN_SECONDS = 60
signal.alarm(8)  # hard deadline: never hold Claude longer
STATE = config.STATE_DIR
os.makedirs(STATE, exist_ok=True)



def bot_running():
    """Same check as bot.sh `alive`: the pid file names a live bot.py process."""
    try:
        pid = int(open(config.PID_FILE).read().strip())
        os.kill(pid, 0)
        import subprocess
        cmd = subprocess.run(["ps", "-p", str(pid), "-o", "command="],
                             capture_output=True, text=True, timeout=3).stdout
        return "bot.py" in cmd
    except Exception:
        return False


# The menu bar "Stop" switches notifications off too: stay silent while the bot is stopped.
if not bot_running():
    sys.exit(0)

mode = sys.argv[1] if len(sys.argv) > 1 else ""
try:
    data = json.load(sys.stdin)
except Exception:
    data = {}
sid = re.sub(r"[^A-Za-z0-9_-]", "", str(data.get("session_id", "none")))
proj = os.path.basename(data.get("cwd") or "?")
pane = os.environ.get("TMUX_PANE", "")
if not valid_pane(pane):
    pane = ""
stamp = os.path.join(STATE, sid)


footer = FOOTER.format(pane) if pane else ""
slot = pane or sid  # one summary / one pending-action message per session


def duplicate(kind):
    """Skip if the same event for this session was already sent in the last 5 s (double-registered hooks)."""
    p = os.path.join(STATE, f"{sid}.{kind}.last")
    try:
        if time.time() - os.path.getmtime(p) < 5:
            return True
    except OSError:
        pass
    open(p, "w").close()
    return False


if mode in ("stop", "notify") and duplicate(mode):
    sys.exit(0)

if pane and data.get("transcript_path"):
    try:  # remember which transcript belongs to this tmux pane (for the bot's "Відповідь" button)
        tmp = pane_map_path(pane) + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"transcript": data["transcript_path"], "cwd": data.get("cwd", "")}, f)
        os.replace(tmp, pane_map_path(pane))
    except Exception:
        pass

def clear_pending():
    """The pending-action message is stale once the work moves on (new prompt or finished turn)."""
    try:  # queued: the bot's janitor deletes it, the hook never waits on Telegram for this
        msgstore.retire(f"notify:{slot}", msgstore.get(f"notify:{slot}"))
    except Exception:
        pass


if mode == "start":
    with open(stamp, "w") as f:
        f.write(str(int(time.time())))
    clear_pending()
elif mode == "stop":
    if data.get("stop_hook_active"):
        sys.exit(0)
    clear_pending()
    try:
        start = int(open(stamp).read())
    except Exception:
        start = 0
    elapsed = int(time.time()) - start
    if start and elapsed >= MIN_SECONDS:
        summary = last_assistant_text(data.get("transcript_path", ""))[:12000]
        head = f"✅ <b>Завершив:</b> {html_escape(proj)} ({elapsed} с)\n\n"
        parts = split_text(summary)
        key = f"summary:{slot}"
        try:
            old = msgstore.get(key)
        except Exception:
            old = []
        got = 0
        for i, part in enumerate(parts):
            last = i == len(parts) - 1
            r = send_html(compose(head if i == 0 else "", part, footer if last else "", limit=4000),
                          [[{"text": "📺 Екран", "callback_data": f"s:{pane}"}]] if (last and pane) else None)
            new = mids_of(r)
            got += len(new)
            try:
                msgstore.append(key, new)  # tracked at once: an 8 s alarm cannot lose it
            except Exception:
                pass
        if got:
            try:  # one summary per session: the previous one is retired only if the new one arrived
                msgstore.retire(key, old)
            except Exception:
                pass
elif mode == "notify":
    msg = data.get("message", "")
    buttons = None
    screen = ""
    if pane:
        screen = capture(pane, 40)
        opts = []
        for line in screen.splitlines():
            m = re.match(r"^\s*[❯›>]?\s*(\d)\.\s+(.+?)\s*$", line)
            if m:
                opts.append((m.group(1), m.group(2)))
        seen = {}
        for k, v in opts:
            seen[k] = v
        row = []
        for k, v in seen.items():
            star = "⭐ " if re.search(r"recommend|рекоменд", v, re.I) else ""
            row.append([{"text": f"{star}{k}. {v}"[:60], "callback_data": f"k:{pane}:{k}"}])
        row.append([{"text": "⏎ Enter", "callback_data": f"k:{pane}:enter"},
                    {"text": "⎋ Esc", "callback_data": f"k:{pane}:esc"},
                    {"text": "📺 Екран", "callback_data": f"s:{pane}"}])
        buttons = row
        screen = "\n".join(clean_screen(screen).splitlines()[-18:])
    head = f"⚠️ <b>Потрібна дія:</b> {html_escape(proj)}\n{html_escape(msg[:500])}\n\n"
    r = send_html(compose(head, screen, footer, pre=True, keep_end=True) if screen else compose(head, "", footer), buttons)
    try:  # one pending-action message per session: the previous is retired only if the new one arrived
        key = f"notify:{slot}"
        old = msgstore.get(key)
        new = mids_of(r)
        if new:
            msgstore.append(key, new)
            msgstore.retire(key, old)
    except Exception:
        pass
