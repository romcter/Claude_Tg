"""Persistent registry of bot message_ids, shared by bot.py and notify.py (separate processes).

keys: logical slot -> list of message_ids currently "alive" in that slot (e.g. summary:%3, notify:%3, screen:%3).
ttl:  [message_id, delete_after_epoch] pairs for messages that expire on their own.
All access goes through a file lock, so hooks and the bot never overwrite each other.
"""
import fcntl, json, os, time
import config

_PATH = os.path.join(config.STATE_DIR, "messages.json")
_LOCK = _PATH + ".lock"


def _txn(fn):
    os.makedirs(config.STATE_DIR, exist_ok=True)
    with open(_LOCK, "a") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        try:
            with open(_PATH) as f:
                data = json.load(f)
            if not isinstance(data, dict):
                raise ValueError
        except Exception:
            data = {}
        data.setdefault("keys", {})
        data.setdefault("ttl", [])
        res = fn(data)
        tmp = _PATH + ".tmp"
        with open(tmp, "w") as f:
            json.dump(data, f)
        os.replace(tmp, _PATH)
        return res


def _ids(mids):
    if mids is None:
        return []
    if isinstance(mids, int):
        return [mids]
    return [m for m in mids if isinstance(m, int)]


def get(key):
    return _txn(lambda d: list(d["keys"].get(key, [])))


def put(key, mids):
    """Make `mids` the only live messages of the slot; return the previous ones (caller deletes them)."""
    mids = _ids(mids)

    def f(d):
        old = list(d["keys"].get(key, []))
        if mids:
            d["keys"][key] = mids
        else:
            d["keys"].pop(key, None)
        return [m for m in old if m not in mids]
    return _txn(f)


def take(key):
    """Remove the slot and return its message_ids (caller deletes them)."""
    return _txn(lambda d: list(d["keys"].pop(key, [])))


def forget(mid):
    """Drop a message_id from every slot (it was deleted elsewhere)."""
    def f(d):
        for k in list(d["keys"]):
            d["keys"][k] = [m for m in d["keys"][k] if m != mid]
            if not d["keys"][k]:
                del d["keys"][k]
    _txn(f)


def append(key, mids):
    """Track new messages in a slot right after they were sent (so a killed process loses nothing)."""
    mids = _ids(mids)
    if not mids:
        return

    def f(d):
        cur = d["keys"].setdefault(key, [])
        cur.extend(m for m in mids if m not in cur)
    _txn(f)


def retire(key, old):
    """Old messages of a slot are replaced: untrack them and queue them for deletion (one atomic step)."""
    old = _ids(old)
    if not old:
        return

    def f(d):
        cur = [m for m in d["keys"].get(key, []) if m not in old]
        if cur:
            d["keys"][key] = cur
        else:
            d["keys"].pop(key, None)
        d["ttl"].extend([m, 0, 0] for m in old)
    _txn(f)


def keys():
    return _txn(lambda d: {k: list(v) for k, v in d["keys"].items()})


def expire_in(mids, seconds, tries=0):
    """Queue messages for deletion `seconds` from now (`tries` counts failed delete attempts)."""
    mids = _ids(mids)
    if not mids:
        return
    at = time.time() + seconds

    def f(d):
        d["ttl"].extend([m, at, tries] for m in mids)
    _txn(f)


def due():
    """[(message_id, tries)] whose time is up; they are removed from the registry."""
    now = time.time()

    def f(d):
        out, keep = [], []
        for e in d["ttl"]:
            try:
                m, at, tries = e[0], float(e[1]), (e[2] if len(e) > 2 else 0)
            except Exception:
                continue  # drop malformed entries instead of breaking the janitor
            (out if at <= now else keep).append((m, tries) if at <= now else [m, at, tries])
        d["ttl"] = keep
        return out
    return _txn(f)
