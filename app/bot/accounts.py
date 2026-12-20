"""Own account registry (replaces CC Switch). An account is a CLAUDE_CONFIG_DIR folder.
The default account is the regular ~/.claude. Tokens are never read here: login validity is
judged only by presence of the keychain item that Claude Code itself creates."""
import contextlib, fcntl, hashlib, json, os, re, subprocess, tempfile, time, uuid

HOME = os.path.expanduser("~")
APP_HOME = os.environ.get("CCTB_HOME") or os.path.join(HOME, "Library", "Application Support", "Claude_Tg")
REG = os.path.join(APP_HOME, "accounts.json")
ACC_DIR = os.path.join(APP_HOME, "accounts")
DEFAULT_ID = "default"
_ID_RE = re.compile(r"^[0-9a-f]{12}$")


def _load(for_write=False):
    """Read the registry. A missing file is empty. An unreadable/corrupt one is empty for reading,
    but an error for writing, so a bad file is never silently overwritten."""
    try:
        d = json.load(open(REG))
        if isinstance(d, dict) and isinstance(d.get("accounts"), list):
            d["accounts"] = [a for a in d["accounts"] if isinstance(a, dict)]
            return d
        raise ValueError("bad registry shape")
    except FileNotFoundError:
        return {"accounts": []}
    except Exception:
        if for_write:
            raise RuntimeError("accounts.json is unreadable; fix or remove it by hand")
        return {"accounts": []}


def _save(d):
    os.makedirs(APP_HOME, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=APP_HOME, prefix="accounts.", suffix=".tmp")
    with os.fdopen(fd, "w") as f:
        json.dump(d, f, ensure_ascii=False, indent=1)
    os.replace(tmp, REG)


@contextlib.contextmanager
def _locked():
    """Serialise load-modify-save across processes."""
    os.makedirs(APP_HOME, exist_ok=True)
    with open(os.path.join(APP_HOME, "accounts.lock"), "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        yield


def account_uuid(cfg_dir):
    """accountUuid from the .claude.json of the account (None = default ~/.claude.json). No tokens involved."""
    path = os.path.join(cfg_dir, ".claude.json") if cfg_dir else os.path.join(HOME, ".claude.json")
    try:
        return json.load(open(path))["oauthAccount"]["accountUuid"]
    except Exception:
        return None


def account_email(cfg_dir):
    path = os.path.join(cfg_dir, ".claude.json") if cfg_dir else os.path.join(HOME, ".claude.json")
    try:
        return json.load(open(path))["oauthAccount"]["emailAddress"]
    except Exception:
        return None


def email_name(email):
    """Account label from an email: everything before the @."""
    local = (email or "").split("@")[0].strip()
    return local[:30] or None


GENERIC = re.compile(r"^(Акаунт \d+|Новий акаунт( \d+)?)$")


def _unique(base, taken):
    names = {t.lower() for t in taken}
    if base.lower() not in names:
        return base
    n = 2
    while f"{base} {n}".lower() in names:
        n += 1
    return f"{base} {n}"


def _autoname(d):
    """Rename generic entries (imported 'Акаунт N', fresh 'Новий акаунт') to the email local part. Returns changed?"""
    changed = False
    for a in d["accounts"]:
        if not GENERIC.match(str(a.get("name", ""))) or not isinstance(a.get("dir"), str):
            continue
        base = email_name(account_email(a["dir"]))
        if base:
            taken = [str(x.get("name", "")) for x in d["accounts"] if x is not a]
            a["name"] = _unique(base, taken)
            changed = True
    return changed


def _dedupe(d):
    """Entries that are the same account (same accountUuid) as the default are hidden ("shadowed"), not deleted:
    they reappear if the default ~/.claude is later signed in as someone else. Among registered entries sharing
    one accountUuid, the extra ones are unregistered: keep the one with a valid login, then the re-authorized one,
    then the oldest. Nothing is deleted on disk."""
    changed, default_uuid = False, account_uuid(None)
    groups = {}
    for a in d["accounts"]:
        if a.get("new"):  # fresh login not yet reconciled: never touch it here
            continue
        u = account_uuid(a["dir"]) if isinstance(a.get("dir"), str) else None
        if not u:
            continue
        if default_uuid and u == default_uuid:
            if not a.get("shadowed"):
                a["shadowed"] = True
                changed = True
        else:
            if a.get("shadowed"):
                del a["shadowed"]
                changed = True
            groups.setdefault(u, []).append(a)
    drop = []
    for g in groups.values():
        if len(g) > 1:
            g.sort(key=lambda a: (not login_ok(a["dir"]), not a.get("reauthorized"), a.get("added", 0)))
            drop.extend(g[1:])
    if drop:
        d["accounts"] = [a for a in d["accounts"] if not any(a is x for x in drop)]
        changed = True
    return changed


def autoname():
    with _locked():
        d = _load(for_write=True)
        c1 = _dedupe(d)
        c2 = _autoname(d)
        if c1 or c2:
            _save(d)


def keychain_service(cfg_dir):
    """Name of the keychain item Claude Code uses for this config dir (None = default ~/.claude)."""
    if not cfg_dir:
        return "Claude Code-credentials"
    return "Claude Code-credentials-" + hashlib.sha256(cfg_dir.encode()).hexdigest()[:8]


def login_ok(cfg_dir):
    """True if the keychain item exists (attributes only, no secret is requested)."""
    try:
        r = subprocess.run(["security", "find-generic-password", "-s", keychain_service(cfg_dir)],
                           capture_output=True, timeout=15)
        return r.returncode == 0
    except Exception:
        return False


def load_accounts():
    """[(uid, name, config_dir_or_None, is_default, login_ok)] — same shape the bot already uses."""
    dn = email_name(account_email(None))
    out = [(DEFAULT_ID, f"Основний ({dn})" if dn else "Основний", None, True, login_ok(None))]
    for a in _load()["accounts"]:
        d = a.get("dir", "")
        if a.get("shadowed"):  # same account as the default one
            continue
        if _ID_RE.match(str(a.get("id", ""))) and isinstance(d, str) and os.path.isdir(d):
            out.append((a["id"], a.get("name") or "Акаунт", d, False, login_ok(d)))
    return out


def add_account(name=None):
    """Create an empty config dir and register it right away. Without a name it is called 'Новий акаунт'
    until the authorization finishes, then it is renamed after the email."""
    name = re.sub(r"\s+", " ", name or "").strip()[:30]
    with _locked():
        d = _load(for_write=True)
        taken = [str(a.get("name", "")) for a in d["accounts"]]
        if name:
            if name.lower() in {t.lower() for t in taken}:
                raise ValueError("name exists")
        else:
            name = _unique("Новий акаунт", taken)
        aid = uuid.uuid4().hex[:12]
        path = os.path.join(ACC_DIR, aid)
        os.makedirs(path, mode=0o700, exist_ok=True)
        d["accounts"].append({"id": aid, "name": name, "dir": path, "added": int(time.time()), "new": True})
        _save(d)
    return aid, path


def login_command(aid):
    """Shell command for a Terminal window that starts the login flow for this account."""
    a = next((x for x in _load()["accounts"] if x.get("id") == aid and isinstance(x.get("dir"), str)), None)
    if not a:
        raise KeyError(aid)
    return f"CLAUDE_CONFIG_DIR='{a['dir']}' claude"


def remove_account(aid):
    """Unregister only. Files and keychain item are left alone (never delete credentials).
    The default account cannot be removed. Returns True if an entry was removed."""
    if not _ID_RE.match(str(aid)):
        raise ValueError("unknown account id")
    with _locked():
        d = _load(for_write=True)
        left = [a for a in d["accounts"] if a.get("id") != aid]
        if len(left) == len(d["accounts"]):
            return False
        d["accounts"] = left
        _save(d)
        return True


def reconcile(aid):
    """Call after a successful authorization. Detects whether the account just authorized is one we
    already have (same accountUuid). Output: pending | ok | dup-default | dup|<name>.
    For a freshly added entry that duplicates a registered account, the existing account takes the
    fresh login folder and the extra entry is unregistered. Nothing on disk or in the keychain is deleted."""
    with _locked():
        d = _load(for_write=True)
        me = next((a for a in d["accounts"] if a.get("id") == aid and isinstance(a.get("dir"), str)), None)
        if not me:
            return "pending"
        u = account_uuid(me["dir"])
        if not u:
            return "pending"
        is_new = bool(me.get("new"))
        if account_uuid(None) == u:
            if is_new:
                d["accounts"] = [a for a in d["accounts"] if a is not me]
                _save(d)
            return "dup-default"
        other = next((a for a in d["accounts"] if a is not me and isinstance(a.get("dir"), str)
                      and account_uuid(a["dir"]) == u), None)
        if other:
            if is_new:
                other["dir"] = me["dir"]
                other["reauthorized"] = int(time.time())
                d["accounts"] = [a for a in d["accounts"] if a is not me]
                _save(d)
            return "dup|" + str(other.get("name", ""))
        if is_new:
            me.pop("new", None)
        if _autoname(d) or is_new:
            _save(d)
        return "ok"


def import_ccswitch():
    """Register existing CC Switch account folders by path (the keychain item is tied to the path,
    so folders are referenced, not copied). Returns number of newly imported accounts."""
    ccs = os.path.join(HOME, ".cc-switch")
    try:
        meta = json.load(open(os.path.join(ccs, "claude_accounts.json")))["accounts"]
    except Exception:
        return 0
    mine = account_uuid(None)
    n = 0
    with _locked():
        d = _load(for_write=True)
        known = {a.get("dir") for a in d["accounts"]}
        known_uuids = {account_uuid(a["dir"]) for a in d["accounts"] if isinstance(a.get("dir"), str)}
        known_uuids.add(account_uuid(None))
        known_uuids.discard(None)
        for i, (_, a) in enumerate(sorted(meta.items(), key=lambda kv: kv[1].get("addedAt", 0)), 1):
            lid = str(a.get("localId", ""))
            path = os.path.join(ccs, "claude-accounts", lid, "config")
            if not re.match(r"^[0-9a-f]{32}$", lid) or not os.path.isdir(path) or path in known:
                continue
            if account_uuid(path) in known_uuids:  # same account is already registered (or is the default)
                continue
            d["accounts"].append({"id": uuid.uuid4().hex[:12], "name": f"Акаунт {i}", "dir": path,
                                  "added": int(time.time()), "imported": "cc-switch"})
            n += 1
        _save(d)
    return n


if __name__ == "__main__":
    import sys
    cmd = sys.argv[1:2]
    if cmd == ["list"]:
        for u, n, c, dflt, ok in load_accounts():
            print(u, n, c or "~/.claude", "login" if ok else "NO-LOGIN")
    elif cmd == ["json"]:
        print(json.dumps([{"id": u, "name": n, "dir": c, "default": d, "login": ok}
                          for u, n, c, d, ok in load_accounts()], ensure_ascii=False))
    elif cmd == ["autoname"]:
        try:
            autoname()
        except Exception as e:
            print(e, file=sys.stderr); sys.exit(3)
    elif cmd == ["reconcile"]:
        try:
            print(reconcile(sys.argv[2]))
        except Exception as e:
            print(e, file=sys.stderr); sys.exit(3)
    elif cmd == ["config-dir"]:
        a = next((x for x in _load()["accounts"] if x.get("id") == sys.argv[2] and isinstance(x.get("dir"), str)), None)
        if not a:
            sys.exit(2)
        print(a["dir"])
    elif cmd == ["login-cmd"]:
        print(login_command(sys.argv[2]))
    elif cmd == ["add"]:
        try:
            print(*add_account(" ".join(sys.argv[2:])))
        except ValueError as e:
            print(e, file=sys.stderr); sys.exit(2)
        except Exception as e:
            print(e, file=sys.stderr); sys.exit(3)
    elif cmd == ["remove"]:
        try:
            print("removed" if remove_account(sys.argv[2] if len(sys.argv) > 2 else "") else "absent")
        except ValueError as e:
            print(e, file=sys.stderr); sys.exit(2)
        except Exception as e:
            print(e, file=sys.stderr); sys.exit(3)
    elif cmd == ["import-ccswitch"]:
        print(import_ccswitch())
    else:
        print("usage: accounts.py list | json | login-cmd <id> | add <name> | remove <id> | import-ccswitch")
