"""Read-only OAuth usage lookup. Reads the access token from the macOS keychain item that Claude Code
itself created, makes one GET, never refreshes or stores the token, never prints it."""
import datetime, getpass, hashlib, json, subprocess, time, urllib.error, urllib.request

URL = "https://api.anthropic.com/api/oauth/usage"


def service_for(cfg_dir):
    if not cfg_dir:
        return "Claude Code-credentials"
    return "Claude Code-credentials-" + hashlib.sha256(cfg_dir.encode()).hexdigest()[:8]


def _iso(v):
    if not v:
        return None
    try:
        return datetime.datetime.fromisoformat(str(v).replace("Z", "+00:00")).timestamp()
    except Exception:
        return None


def fetch(cfg_dir):
    """-> {"ok": True, "five": pct, "five_reset": ts, "week": pct, "week_reset": ts} or {"ok": False, "err": code}"""
    try:
        r = subprocess.run(["security", "find-generic-password", "-s", service_for(cfg_dir), "-a", getpass.getuser(), "-w"],
                           capture_output=True, text=True, timeout=15)
    except Exception:
        return {"ok": False, "err": "keychain_timeout"}
    if r.returncode != 0:
        return {"ok": False, "err": "keychain"}
    try:
        oauth = json.loads(r.stdout)["claudeAiOauth"]
        token = oauth["accessToken"]
        exp = oauth.get("expiresAt")
    except Exception:
        return {"ok": False, "err": "format"}
    if isinstance(exp, (int, float)) and exp / 1000 < time.time():
        return {"ok": False, "err": "token_expired"}
    req = urllib.request.Request(URL, headers={"Authorization": "Bearer " + token, "anthropic-beta": "oauth-2025-04-20",
                                               "Accept": "application/json", "User-Agent": "claude-code-telegram-bot"})
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            d = json.load(resp)
    except urllib.error.HTTPError as e:
        return {"ok": False, "err": f"http_{e.code}"}
    except Exception:
        return {"ok": False, "err": "network"}
    f, w = d.get("five_hour") or {}, d.get("seven_day") or {}
    return {"ok": True, "five": f.get("utilization"), "five_reset": _iso(f.get("resets_at")),
            "week": w.get("utilization"), "week_reset": _iso(w.get("resets_at"))}
