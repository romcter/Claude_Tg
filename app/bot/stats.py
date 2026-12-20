"""Token and API-equivalent cost statistics from Claude Code transcripts (<config dir>/projects/**/*.jsonl).
Reads only usage counters, model names, ids and timestamps. Never reads message text or credentials.
Prices come from the public LiteLLM table, cached for 24 h. Dollars are API-equivalent, not real spend
on a subscription."""
import collections, datetime, glob, json, os, re, sys, tempfile, time, urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import accounts

PRICE_URL = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
PRICE_CACHE = os.path.join(accounts.APP_HOME, "pricing-v2.json")
PRICE_FAIL = os.path.join(accounts.APP_HOME, "pricing.fail")  # mtime = last failed download, retry after 1 h
KEEP_RE = re.compile(r"^((input|output)_cost_per_token|cache_(creation|read)_input_token_cost(_above_1hr)?)(_above_\d+k_tokens)?$")


def _valid(x):
    return isinstance(x, dict) and bool(x)


def load_prices(max_age=86400, fetch=True):
    """{model_id: {field: price}} for Claude models, or {} when unavailable."""
    try:
        if time.time() - os.path.getmtime(PRICE_CACHE) < max_age:
            x = json.load(open(PRICE_CACHE))
            if _valid(x):
                return x
    except Exception:
        pass
    recently_failed = False
    try:
        recently_failed = time.time() - os.path.getmtime(PRICE_FAIL) < 3600
    except OSError:
        pass
    if fetch and not recently_failed:
        try:
            with urllib.request.urlopen(urllib.request.Request(PRICE_URL, headers={"User-Agent": "claude-telegram-stats"}), timeout=15) as r:
                raw = json.load(r)
            out = {}
            for k, v in raw.items():
                if isinstance(v, dict) and k.startswith("claude") and "/" not in k and v.get("litellm_provider") == "anthropic":
                    e = {f: x for f, x in v.items() if KEEP_RE.match(f) and isinstance(x, (int, float))}
                    fast = (v.get("provider_specific_entry") or {}).get("fast")
                    if isinstance(fast, (int, float)):
                        e["fast"] = fast
                    out[k] = e
            if not _valid(out):
                raise ValueError("empty price table")
            os.makedirs(accounts.APP_HOME, exist_ok=True)
            fd, tmp = tempfile.mkstemp(dir=accounts.APP_HOME, prefix="pricing.", suffix=".tmp")
            with os.fdopen(fd, "w") as f:
                json.dump(out, f)
            os.replace(tmp, PRICE_CACHE)
            return out
        except Exception:
            try:
                os.makedirs(accounts.APP_HOME, exist_ok=True)
                open(PRICE_FAIL, "w").close()
            except OSError:
                pass
    try:  # stale cache is better than nothing
        x = json.load(open(PRICE_CACHE))
        return x if _valid(x) else {}
    except Exception:
        return {}


def price_for(prices, model):
    """Exact id, or the id without a -YYYYMMDD date suffix. Anything else is unpriced (never guess)."""
    if model in prices:
        return prices[model]
    base = re.sub(r"-\d{8}$", "", model)
    return prices.get(base)


def cost(p, inp, out, cw5, cw1h, cr, fast=False):
    """API-equivalent dollars for one request. Long-context rule (as billed by Anthropic): when the request's
    total input (input + cache writes + cache reads) exceeds a model's threshold, the WHOLE request,
    output included, uses the higher rates. The threshold comes from the table's *_above_<N>k_tokens fields."""
    total_in = inp + cw5 + cw1h + cr
    th = [int(m.group(1)) for k in p for m in [re.search(r"_above_(\d+)k_tokens$", k)] if m]
    n = max((t for t in th if total_in > t * 1000), default=None)

    def rate(name, default=0.0):
        if n is not None and f"{name}_above_{n}k_tokens" in p:
            return p[f"{name}_above_{n}k_tokens"]
        return p.get(name, default)

    r_in = rate("input_cost_per_token")
    r_cw = rate("cache_creation_input_token_cost", r_in * 1.25)
    c = (inp * r_in + out * rate("output_cost_per_token") + cw5 * r_cw
         + cw1h * rate("cache_creation_input_token_cost_above_1hr", r_cw)
         + cr * rate("cache_read_input_token_cost"))
    return c * (p.get("fast", 1) if fast else 1)


def iter_usage(cfg_dir, since_ts=0):
    """Yield (day, hour, model, inp, out, cw5, cw1h, cr, fast) per unique request. Deduped by messageId:requestId."""
    root = os.path.join(cfg_dir or os.path.join(accounts.HOME, ".claude"), "projects")
    seen = set()
    for f in glob.glob(os.path.join(root, "**", "*.jsonl"), recursive=True):
        try:
            if os.path.getmtime(f) < since_ts:
                continue
            fh = open(f, encoding="utf-8", errors="ignore")
        except OSError:
            continue
        with fh:
            for line in fh:
                if '"usage"' not in line:
                    continue
                try:
                    d = json.loads(line)
                    m = d["message"]
                    u = m["usage"]
                    model = m.get("model") or ""
                    if not model or model.startswith("<"):
                        continue
                    mid, rid = m.get("id"), d.get("requestId")
                    if mid and rid:
                        if (mid, rid) in seen:
                            continue
                        seen.add((mid, rid))
                    ts = datetime.datetime.fromisoformat(str(d["timestamp"]).replace("Z", "+00:00")).astimezone()
                except Exception:
                    continue
                cc = u.get("cache_creation") or {}
                cw1h = int(cc.get("ephemeral_1h_input_tokens") or 0)
                cw_all = int(u.get("cache_creation_input_tokens") or 0)
                cw5 = int(cc.get("ephemeral_5m_input_tokens")) if "ephemeral_5m_input_tokens" in cc else max(cw_all - cw1h, 0)
                yield (ts.strftime("%Y-%m-%d"), ts.hour, model, int(u.get("input_tokens") or 0), int(u.get("output_tokens") or 0),
                       cw5, cw1h, int(u.get("cache_read_input_tokens") or 0), u.get("speed") == "fast")


def collect(days=30, prices=None):
    """{account_name: {day: {"tokens": n, "cost": $, "unpriced": n}}}, by_model {model: {...}} over the last `days` days."""
    prices = load_prices() if prices is None else prices
    today = datetime.date.today()
    first = (today - datetime.timedelta(days=days - 1)).isoformat()
    since = time.mktime((today - datetime.timedelta(days=days)).timetuple())
    res, models = {}, collections.defaultdict(lambda: {"tokens": 0, "cost": 0.0})
    # Several accounts can share one projects folder (e.g. CC Switch symlinks it), so every real
    # folder is counted once and the accounts that share it are reported together.
    groups = collections.OrderedDict()
    for uid, name, cfg, _, _ in accounts.load_accounts():
        real = os.path.realpath(os.path.join(cfg or os.path.join(accounts.HOME, ".claude"), "projects"))
        groups.setdefault(real, []).append((name, cfg))
    for real, members in groups.items():
        label = members[0][0] if len(members) == 1 else "Спільна історія: " + ", ".join(m[0].split(" (")[0] for m in members)
        cfg = members[0][1]
        per = collections.defaultdict(lambda: {"tokens": 0, "cost": 0.0, "unpriced": 0})
        for day, _hour, model, inp, out, cw5, cw1h, cr, fast in iter_usage(cfg, since):
            if day < first:
                continue
            tok = inp + out + cw5 + cw1h + cr
            p = price_for(prices, model)
            r = per[day]
            r["tokens"] += tok
            if p:
                c = cost(p, inp, out, cw5, cw1h, cr, fast)
                r["cost"] += c
                models[model]["cost"] += c
            else:
                r["unpriced"] += tok
            models[model]["tokens"] += tok
        res[label] = dict(per)
    return res, dict(models)


def dashboard(range_key="today"):
    """Data for the dashboard window. range_key: today | 7 | 30 | all. Each real projects folder is counted once."""
    prices = load_prices()
    today = datetime.date.today()
    if range_key == "today":
        first, since = today.isoformat(), time.mktime(today.timetuple())
    elif range_key == "all":
        first, since = "0000-00-00", 0
    else:
        n = max(1, min(int(range_key), 3650))
        first = (today - datetime.timedelta(days=n - 1)).isoformat()
        since = time.mktime((today - datetime.timedelta(days=n)).timetuple())
    seen_dirs, rows = set(), []
    for uid, name, cfg, _, _ in accounts.load_accounts():
        real = os.path.realpath(os.path.join(cfg or os.path.join(accounts.HOME, ".claude"), "projects"))
        if real in seen_dirs:
            continue
        seen_dirs.add(real)
        rows.extend(r for r in iter_usage(cfg, since) if r[0] >= first)
    unpriced_tokens = 0
    tot = {"cost": 0.0, "requests": 0, "input": 0, "output": 0, "cache_creation": 0, "cache_read": 0}
    by_bucket = collections.defaultdict(lambda: {"tokens": 0, "requests": 0, "cost": 0.0})
    models = collections.defaultdict(lambda: {"tokens": 0, "requests": 0, "cost": 0.0})
    days = sorted({r[0] for r in rows})
    monthly = range_key == "all" and days and (datetime.date.fromisoformat(days[-1]) - datetime.date.fromisoformat(days[0])).days > 90
    for day, hour, model, inp, out, cw5, cw1h, cr, fast in rows:
        p = price_for(prices, model)
        c = cost(p, inp, out, cw5, cw1h, cr, fast) if p else 0.0
        tok = inp + out + cw5 + cw1h + cr
        if not p:
            unpriced_tokens += tok
        key = f"{hour:02d}" if range_key == "today" else (day[:7] if monthly else day[5:] if range_key != "all" else day)
        for agg in (by_bucket[key], models[model]):
            agg["tokens"] += tok; agg["requests"] += 1; agg["cost"] += c
        tot["cost"] += c; tot["requests"] += 1; tot["input"] += inp; tot["output"] += out
        tot["cache_creation"] += cw5 + cw1h; tot["cache_read"] += cr
    # continuous axis so gaps show as empty bars
    if range_key == "today":
        keys = [f"{h:02d}" for h in range(24)]
    elif range_key == "all":
        keys = sorted(by_bucket)
    else:
        n = int(range_key)
        keys = [(today - datetime.timedelta(days=n - 1 - i)).isoformat()[5:] for i in range(n)]
    series = [{"label": k, **by_bucket.get(k, {"tokens": 0, "requests": 0, "cost": 0.0})} for k in keys]
    top = sorted(({"model": m, **v} for m, v in models.items()), key=lambda r: -r["cost"] if prices else -r["tokens"])
    return {"totals": tot, "series": series, "models": top, "priced": bool(prices), "unpriced_tokens": unpriced_tokens}


def fmt_tokens(n):
    return f"{n/1e9:.2f}B" if n >= 1e9 else f"{n/1e6:.1f}M" if n >= 1e6 else f"{n/1e3:.0f}K" if n >= 1e3 else str(n)


def summary(days_list=(1, 7, 30)):
    """Plain-text report: per account, today / 7 days / 30 days. Returns (text, total_today_cost)."""
    prices = load_prices()
    data, models = collect(max(days_list), prices)
    today = datetime.date.today()
    cut = {n: (today - datetime.timedelta(days=n - 1)).isoformat() for n in days_list}
    lines, tot = [], {n: [0, 0.0] for n in days_list}
    for name, per in data.items():
        row = []
        for n in days_list:
            t = sum(v["tokens"] for d, v in per.items() if d >= cut[n])
            c = sum(v["cost"] for d, v in per.items() if d >= cut[n])
            tot[n][0] += t; tot[n][1] += c
            row.append(f"{fmt_tokens(t)} · ${c:,.2f}")
        if any(per.values()):
            lines.append((name, row))
    label = {1: "сьогодні", 7: "7 днів", 30: "30 днів"}
    out = ["Статистика (еквівалент цін API, не реальні витрати за підписку)"]
    if not prices:
        out.append("⚠️ Ціни недоступні (немає мережі), суми в $ можуть бути занижені.")
    for name, row in lines:
        out.append(f"\n{name}\n" + "\n".join(f"  {label.get(n, str(n)+' дн')}: {r}" for n, r in zip(days_list, row)))
    out.append("\nРазом\n" + "\n".join(f"  {label.get(n, str(n)+' дн')}: {fmt_tokens(tot[n][0])} · ${tot[n][1]:,.2f}" for n in days_list))
    unpriced = {m: v["tokens"] for m, v in models.items() if prices and not price_for(prices, m)}
    if unpriced:
        out.append("\n⚠️ Без ціни (не враховано в $): " + ", ".join(f"{m} ({fmt_tokens(t)})" for m, t in unpriced.items()))
    top = sorted(models.items(), key=lambda kv: -kv[1]["cost"])[:4]
    if top:
        out.append("\nМоделі (30 днів)\n" + "\n".join(f"  {m}: {fmt_tokens(v['tokens'])} · ${v['cost']:,.2f}" for m, v in top))
    return "\n".join(out), tot[days_list[0]][1]


if __name__ == "__main__":
    import sys
    a = sys.argv[1:2]
    if a == ["dashboard"]:
        print(json.dumps(dashboard(sys.argv[2] if len(sys.argv) > 2 else "today"), ensure_ascii=False))
    elif a == ["today-cost"]:
        if not load_prices():
            sys.exit(3)
        print(f"{summary((1,))[1]:.2f}")
    elif a == ["json"]:
        d, m = collect(int(sys.argv[2]) if len(sys.argv) > 2 else 30)
        print(json.dumps({"accounts": d, "models": m}, ensure_ascii=False))
    else:
        print(summary()[0])
