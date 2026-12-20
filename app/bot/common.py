import html, json, os, re, subprocess, urllib.error, urllib.request, urllib.parse

import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import config
from config import HOME
API = "https://api.telegram.org/bot{}/{}"


def load_env():
    env = {}
    with open(config.ENV_FILE) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip()
    return env


ENV = load_env()
TOKEN = ENV["TG_TOKEN"]
CHAT_ID = int(ENV["TG_CHAT_ID"])


def tg(method, params=None, timeout=60):
    data = urllib.parse.urlencode(
        {k: (json.dumps(v) if isinstance(v, (dict, list)) else v) for k, v in (params or {}).items()}
    ).encode()
    req = urllib.request.Request(API.format(TOKEN, method), data=data)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            res = json.load(r)
    except urllib.error.HTTPError as e:
        try:
            res = json.load(e)
        except Exception:
            res = {"ok": False}
    except Exception as e:
        print("tg error:", method, type(e).__name__, flush=True)
        return {"ok": False}
    if not res.get("ok"):
        print("tg failed:", method, res.get("error_code"), res.get("description"), flush=True)
    return res


def tmux(*args):
    try:
        r = subprocess.run([config.TMUX, *args], capture_output=True, text=True, timeout=3)
        return r.returncode, r.stdout
    except Exception:
        return 1, ""


PANE_RE = re.compile(r"^%\d+$")


def valid_pane(p):
    if not PANE_RE.match(p or ""):
        return False
    rc, out = tmux("list-panes", "-a", "-F", "#{pane_id}")
    return rc == 0 and p in out.split()


def capture(pane, lines=40):
    rc, out = tmux("capture-pane", "-p", "-t", pane, "-S", f"-{lines}")
    return out.rstrip() if rc == 0 else ""


def html_escape(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


FOOTER = "\n\n⌗ {} · reply = новий текст у сесію"


def send_html(text, buttons=None, timeout=8):
    p = {"chat_id": CHAT_ID, "text": text, "parse_mode": "HTML"}
    if buttons:
        p["reply_markup"] = {"inline_keyboard": buttons}
    r = tg("sendMessage", p, timeout=timeout)
    if not r.get("ok"):
        p["text"] = html.unescape(re.sub(r"<[^>]+>", "", text))[:4000]
        del p["parse_mode"]
        r = tg("sendMessage", p, timeout=timeout)
    return r


def mids_of(r):
    """message_id list from a sendMessage response (empty if it failed)."""
    mid = ((r or {}).get("result") or {}).get("message_id")
    return [mid] if isinstance(mid, int) else []


MAX_DELETE_TRIES = 5
RETRY_AFTER = 120


def delete_messages(mids, timeout=5, tries=0):
    """Delete messages; a failure that may be temporary (network, 429) is queued for a later retry.
    'not found' / 'can't be deleted' (gone or older than 48 h) is final and silently forgotten."""
    import msgstore
    for m in mids or []:
        r = tg("deleteMessage", {"chat_id": CHAT_ID, "message_id": m}, timeout=timeout)
        if r.get("ok"):
            continue
        d = str(r.get("description", "")).lower()
        if "not found" in d or "can't be deleted" in d or "can’t be deleted" in d or tries + 1 >= MAX_DELETE_TRIES:
            continue
        try:
            msgstore.expire_in([m], RETRY_AFTER, tries + 1)
        except Exception:
            pass


def replace_slot(key, r, timeout=10):
    """A new message `r` (sendMessage result) replaces the slot's old ones. If sending failed, keep the old."""
    import msgstore
    new = mids_of(r)
    if new:
        delete_messages(msgstore.put(key, new), timeout=timeout)


def compose(header, body, footer="", pre=False, keep_end=False, limit=3900):
    """header/footer are HTML-safe; body is raw text, truncated BEFORE escaping so tags stay balanced."""
    room = limit - len(header) - len(footer) - 20
    b = body
    while b and len(html_escape(b)) > room:
        n = int(len(b) * 0.85)
        b = b[len(b) - n:] if keep_end else b[:n]
    e = html_escape(b)
    return header + (f"<pre>{e}</pre>" if pre else e) + footer


def last_assistant_text(path):
    """Full text of the last assistant message that has text blocks, from a Claude Code transcript (jsonl)."""
    try:
        last = ""
        with open(path) as f:
            for line in f:
                try:
                    e = json.loads(line)
                except Exception:
                    continue
                if e.get("type") == "assistant":
                    parts = [b.get("text", "") for b in e.get("message", {}).get("content", [])
                             if isinstance(b, dict) and b.get("type") == "text"]
                    if "".join(parts).strip():
                        last = "\n".join(parts).strip()
        return last
    except Exception:
        return ""


def split_text(text, limit=3300):
    """Split into chunks whose HTML-escaped length stays <= limit; prefers line boundaries."""
    chunks, cur = [], ""
    for line in text.split("\n"):
        while len(html_escape(line)) > limit:
            cut = max(1, int(len(line) * limit / max(1, len(html_escape(line)))) - 1)
            if cur:
                chunks.append(cur); cur = ""
            chunks.append(line[:cut]); line = line[cut:]
        cand = (cur + "\n" + line) if cur else line
        if len(html_escape(cand)) > limit:
            chunks.append(cur); cur = line
        else:
            cur = cand
    if cur or not chunks:
        chunks.append(cur)
    return chunks


def pane_map_path(pane):
    return os.path.join(config.STATE_DIR, "pane-" + pane.lstrip("%") + ".json")


_CHROME = [
    re.compile(r"^\s*[─━═\-—_]{4,}\s*$"),              # separator lines
    re.compile(r"^\s*Update available\b"),                # brew update banner
    re.compile(r"^\s*[❯›>]\s*$"),                          # empty input prompt
    re.compile(r"^\s*(Sonnet|Opus|Haiku|Fable)\b.*[·|]"),  # model/limits status line
    re.compile(r"shift\+tab to cycle|auto mode (on|off)|accept edits on|bypass permissions|plan mode on|\? for shortcuts", re.I),
]


def clean_screen(text):
    """Drop Claude Code TUI chrome (separators, status bar, empty prompt) from a captured pane."""
    out = []
    for line in text.splitlines():
        if any(p.search(line) for p in _CHROME):
            continue
        if not line.strip() and (not out or not out[-1].strip()):
            continue  # collapse blank runs
        out.append(line.rstrip())
    while out and not out[-1].strip():
        out.pop()
    return "\n".join(out)
