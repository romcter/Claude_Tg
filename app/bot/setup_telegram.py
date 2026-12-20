"""First-run Telegram setup helper (stdlib only). Used by the menu bar app's wizard.

Commands (all print one JSON line; the token is read from stdin and never put in argv):
  status                      -> {"configured": bool}
  current                     -> {"token": "..."} the saved token ("" if none), for prefilling the wizard;
                                 printed only to the app's pipe, never logged
  validate   (stdin: token)   -> {"ok": true, "username": "..."} | {"ok": false, "error": "..."}
  pair       (stdin: token line, code line) -> waits for a private "/start <code>" (the code is shown only to the
                                 owner through the deep link, so a stranger's /start cannot pair);
                                 {"ok": true, "chat_id": N, "name": "..."} | error
  save       (stdin: JSON {"token","chat_id"}) -> writes the env file with mode 600
The bot must be stopped while pairing (two getUpdates consumers conflict)."""
import json, os, re, sys, tempfile, time, urllib.error, urllib.parse, urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import config

API = "https://api.telegram.org/bot{}/{}"
TOKEN_RE = re.compile(r"^\d{6,12}:[A-Za-z0-9_-]{30,50}$")
PAIR_SECONDS = 120
CODE_RE = re.compile(r"^[A-Za-z0-9]{8,32}$")


def out(obj):
    print(json.dumps(obj, ensure_ascii=False))


def call(token, method, params=None, timeout=15):
    data = urllib.parse.urlencode(params or {}).encode()
    req = urllib.request.Request(API.format(token, method), data=data)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        try:
            return json.load(e)
        except Exception:
            return {"ok": False, "description": f"HTTP {e.code}"}
    except Exception as e:
        return {"ok": False, "description": f"network: {type(e).__name__}"}


def read_token():
    t = sys.stdin.readline().strip()
    return t if TOKEN_RE.match(t) else None


def read_env_lines():
    try:
        with open(config.ENV_FILE, errors="replace") as f:
            return f.read().splitlines()
    except OSError:
        return []


def cmd_status():
    keys = {l.split("=", 1)[0].strip(): l.split("=", 1)[1].strip() for l in read_env_lines()
            if "=" in l and not l.lstrip().startswith("#")}
    ok = bool(keys.get("TG_TOKEN")) and re.fullmatch(r"-?\d+", keys.get("TG_CHAT_ID", "")) is not None
    out({"configured": ok})


def cmd_current():
    keys = {l.split("=", 1)[0].strip(): l.split("=", 1)[1].strip() for l in read_env_lines()
            if "=" in l and not l.lstrip().startswith("#")}
    t = keys.get("TG_TOKEN", "")
    out({"token": t if TOKEN_RE.match(t) else ""})


def cmd_validate():
    token = read_token()
    if not token:
        return out({"ok": False, "error": "format"})
    r = call(token, "getMe")
    if r.get("ok"):
        return out({"ok": True, "username": r["result"].get("username", "")})
    out({"ok": False, "error": "network" if "network" in str(r.get("description")) else "rejected"})


def cmd_pair():
    token = read_token()
    code = sys.stdin.readline().strip()
    if not token or not CODE_RE.match(code):
        return out({"ok": False, "error": "format"})
    deadline = time.time() + PAIR_SECONDS  # counted from the start, including the setup calls below
    info = call(token, "getWebhookInfo", timeout=10)
    if info.get("ok") and (info.get("result") or {}).get("url"):
        return out({"ok": False, "error": "webhook"})  # another service owns this bot: never delete its webhook
    # Skip everything sent before now: getUpdates(offset=-1) returns the newest update, so ack it explicitly.
    r0 = call(token, "getUpdates", {"offset": -1, "timeout": 0}, timeout=10)
    offset = None
    if r0.get("ok") and r0.get("result"):
        offset = r0["result"][-1]["update_id"] + 1
    wanted = "/start " + code
    while time.time() < deadline:
        p = {"timeout": 10, "allowed_updates": json.dumps(["message"])}
        if offset is not None:
            p["offset"] = offset
        r = call(token, "getUpdates", p, timeout=20)
        if not r.get("ok"):
            if "Conflict" in str(r.get("description")):
                return out({"ok": False, "error": "conflict"})
            if r.get("error_code") in (401, 404):  # token revoked or wrong: no point waiting
                return out({"ok": False, "error": "rejected"})
            time.sleep(2)
            continue
        for u in r.get("result", []):
            offset = u["update_id"] + 1
            m = u.get("message") or {}
            chat = m.get("chat") or {}
            if chat.get("type") == "private" and str(m.get("text", "")).strip() == wanted:
                frm = m.get("from") or {}
                name = " ".join(x for x in [frm.get("first_name"), frm.get("last_name")] if x)
                if frm.get("username"):
                    name += f" (@{frm['username']})"
                call(token, "getUpdates", {"offset": offset, "timeout": 0}, timeout=10)  # acknowledge
                return out({"ok": True, "chat_id": chat["id"], "name": name or "?"})
    out({"ok": False, "error": "timeout"})


def cmd_save():
    try:
        d = json.loads(sys.stdin.read())
        token, chat_id = str(d["token"]).strip(), int(d["chat_id"])
    except Exception:
        return out({"ok": False, "error": "input"})
    if not TOKEN_RE.match(token):
        return out({"ok": False, "error": "format"})
    target = os.path.realpath(config.ENV_FILE)  # keep a symlinked env file (dotfiles) intact
    keep = [l for l in read_env_lines() if l.split("=", 1)[0].strip() not in ("TG_TOKEN", "TG_CHAT_ID")]
    lines = keep + [f"TG_TOKEN={token}", f"TG_CHAT_ID={chat_id}"]
    tmp = None
    try:
        d_ = os.path.dirname(target)
        os.makedirs(d_, mode=0o700, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=d_, prefix=".telegram.env.")
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write("\n".join(lines) + "\n")
        os.replace(tmp, target)
    except Exception:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass
        return out({"ok": False, "error": "write"})
    out({"ok": True})


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        {"status": cmd_status, "current": cmd_current, "validate": cmd_validate, "pair": cmd_pair, "save": cmd_save}.get(
            cmd, lambda: out({"ok": False, "error": "usage"}))()
    except Exception:
        out({"ok": False, "error": "internal"})
