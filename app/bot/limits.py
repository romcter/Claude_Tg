"""Rate limits (5-hour and weekly) per account. Live data comes from the read-only OAuth usage lookup
(usage_api.py); when the token is expired it falls back to the last statusline snapshot. Cached 60 s."""
import concurrent.futures, json, os, re, shutil, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import accounts, usage_api

_CACHE = {}


def login_dead(cfg, err):
    """True when the sign-in no longer works. A keychain item alone proves nothing: an expired access token
    is normal (Claude Code renews it), so ask Claude Code itself whether the login still holds."""
    if err == "http_401":
        return True
    if err not in ("token_expired", "format", "keychain"):
        return False
    claude = shutil.which("claude") or next(
        (p for p in ("/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                     os.path.join(accounts.HOME, ".local", "bin", "claude")) if os.access(p, os.X_OK)), None)
    if not claude:
        return False
    env = {k: v for k, v in os.environ.items() if k != "CLAUDE_CONFIG_DIR"}
    if cfg:
        env["CLAUDE_CONFIG_DIR"] = cfg
    env["PATH"] = env.get("PATH", "") + ":/opt/homebrew/bin:/usr/local/bin"
    try:
        r = subprocess.run([claude, "auth", "status"], capture_output=True, text=True, timeout=20, env=env)
        return json.loads(r.stdout).get("loggedIn") is False
    except Exception:
        return False  # unknown is not "dead"


def get_limits(uid, cfg):
    """Live limits via usage API when the token is valid, else last statusline snapshot. Cached 60 s."""
    c = _CACHE.get(uid)
    if c and time.time() - c[0] < 60:
        return c[1]
    res = {"src": None, "err": None}
    r = usage_api.fetch(cfg)
    if r.get("ok"):
        res = {"src": "live", "five": r["five"], "five_reset": r["five_reset"], "week": r["week"], "week_reset": r["week_reset"], "age": 0}
    else:
        res["err"] = r.get("err")
        res["dead"] = login_dead(cfg, res["err"])
        auuid = accounts.account_uuid(cfg)
        if auuid and re.match(r"^[0-9a-fA-F-]{36}$", auuid):
            try:
                sn = json.load(open(os.path.join(accounts.HOME, ".claude", "usage", "accounts", auuid + ".json")))
                rs = lambda v: int(v) if str(v).isdigit() else None
                res.update({"src": "snap", "five": sn.get("five_hour_pct"), "five_reset": rs(sn.get("five_hour_resets_at")),
                            "week": sn.get("seven_day_pct"), "week_reset": rs(sn.get("seven_day_resets_at")),
                            "age": int((time.time() - sn.get("updated_at", 0)) / 60)})
            except Exception:
                pass
    _CACHE[uid] = (time.time(), res)
    return res


def all_accounts_limits():
    """[{id, src, five, five_reset, week, week_reset, err, age}] for every registered account."""
    accs = accounts.load_accounts()
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as ex:
        res = list(ex.map(lambda a: get_limits(a[0], a[2]), accs))
    return [{"id": a[0], **{k: r.get(k) for k in ("src", "five", "five_reset", "week", "week_reset", "err", "age", "dead")}}
            for a, r in zip(accs, res)]


if __name__ == "__main__":
    print(json.dumps(all_accounts_limits()))
