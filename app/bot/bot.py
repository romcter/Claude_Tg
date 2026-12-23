import hashlib, json, os, re, subprocess, sys, threading, time, datetime, traceback
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import *
import msgstore

ROOT = config.PROJECTS_ROOT
KEYS = {str(i): str(i) for i in range(1, 10)}
KEYS.update({"enter": "Enter", "esc": "Escape"})


DONE = []  # message_ids whose buttons were already used

TTL_INFO = 120     # seconds: errors and /accounts, /stats, /help answers disappear on their own
TTL_ANSWER = 600   # seconds: "full last answer" messages disappear on their own


def reply(text, buttons=None, html=True):
    if html:
        return send_html(text, buttons, timeout=15)
    p = {"chat_id": CHAT_ID, "text": text[:4000]}
    if buttons:
        p["reply_markup"] = {"inline_keyboard": buttons}
    return tg("sendMessage", p, timeout=15)


def reply_temp(text, html=True, ttl=TTL_INFO):
    """One-off information: sent now, deleted by the janitor after `ttl` seconds."""
    r = reply(text, None, html)
    msgstore.expire_in(mids_of(r), ttl)
    return r


def sweep_dead_panes():
    """Sessions can end without the bot (/exit, tmux closed, reboot): remove their leftover messages."""
    rc, out = tmux("list-panes", "-a", "-F", "#{pane_id}")
    if rc != 0:
        return  # tmux unreachable: do not guess
    alive = set(out.split())
    for key, mids in msgstore.keys().items():
        slot, _, pane = key.partition(":")
        if slot in ("summary", "notify", "screen") and PANE_RE.match(pane) and pane not in alive:
            delete_messages(msgstore.take(key), timeout=10)


def janitor_loop():
    tick = 0
    while True:
        time.sleep(5)
        tick += 1
        try:
            for m, tries in msgstore.due():
                delete_messages([m], timeout=10, tries=tries)
            if tick % 60 == 0:  # ~5 min: forget messages of sessions that no longer exist
                sweep_dead_panes()
        except Exception as e:
            print("janitor error:", type(e).__name__, flush=True)


def short(name):
    return hashlib.sha1(name.encode()).hexdigest()[:10]


def project_dirs():
    out = []
    for n in sorted(os.listdir(ROOT)):
        p = os.path.join(ROOT, n)
        if not n.startswith(".") and not n.startswith("_") and os.path.isdir(p) and not os.path.islink(p):
            out.append(n)
    return out


import concurrent.futures, usage_api
from accounts import load_accounts, account_uuid
import stats

from limits import get_limits


def all_limits(accs):
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as ex:
        return dict(zip([a[0] for a in accs], ex.map(lambda a: get_limits(a[0], a[2]), accs)))


def fmt_age(m):
    return f"{m} хв" if m < 60 else (f"{m // 60} год" if m < 2880 else f"{m // 1440} дн")


def pct_part(pct, reset, with_date):
    if pct is None:
        return "немає даних"
    now = time.time()
    if not reset:
        return f"{pct:.0f}% (вікно не почато)" if pct == 0 else f"{pct:.0f}%"
    if reset <= now:
        return "0% (вікно скинуто)"
    when = datetime.datetime.fromtimestamp(reset).strftime("%d.%m %H:%M" if with_date else "%H:%M") if reset else "?"
    return f"{pct:.0f}% · {when}"


def stale_note(L):
    if L["src"] == "live":
        return ""
    if L["src"] == "snap":
        return f"\n   (дані {fmt_age(L['age'])} тому, токен прострочений)" if L.get("err") == "token_expired" else f"\n   (дані {fmt_age(L['age'])} тому)"
    return "\n   немає даних: токен прострочений, оновиться після першої сесії" if L.get("err") == "token_expired" else "\n   немає даних"


def cmd_stats():
    try:
        reply_temp(stats.summary()[0], html=False)
    except Exception:
        reply_temp("Не вдалося порахувати статистику.", html=False)


def cmd_accounts():
    try:
        accs = load_accounts()
    except Exception:
        reply_temp("Не вдалося прочитати список акаунтів.")
        return
    lims = all_limits(accs)
    lines = ["<b>Ліміти акаунтів</b>"]
    for uid, name, cfg, act, ok in accs:
        L = lims[uid]
        mark = "✅" if act else ("🟢" if ok else "🔴 потрібен новий логін")
        if L["src"]:
            lines.append(f"<b>{html_escape(name)}</b> {mark}\n   5 год: {pct_part(L.get('five'), L.get('five_reset'), False)}\n   тиждень: {pct_part(L.get('week'), L.get('week_reset'), True)}{stale_note(L)}")
        else:
            lines.append(f"<b>{html_escape(name)}</b> {mark}{stale_note(L)}")
    lines.append("\n✅ активний · 🟢 логін дійсний · 🔴 потрібен новий логін")
    reply_temp("\n".join(lines))


def limit_block(L):
    """Reason string if a limit (5h or weekly) is exhausted and has not reset yet, else None."""
    now = time.time()
    for key, label, with_date in (("week", "тижневий", True), ("five", "5-годинний", False)):
        pct, reset = L.get(key), L.get(key + "_reset")
        if pct is not None and pct >= 100 and reset and reset > now:
            when = datetime.datetime.fromtimestamp(reset).strftime("%d.%m %H:%M" if with_date else "%H:%M")
            return f"{label} ліміт вичерпано, скидання {when}"
    return None


def acct_label(name, active, ok, L):
    if limit_block(L):
        return f"🚫 {name} · ліміт вичерпано"
    mark = "✅" if active else ("🟢" if ok else "🔴")
    if L.get("src") and L.get("five") is not None:
        now = time.time()
        f = "0" if (L.get("five_reset") or 1e18) <= now else f"{L['five']:.0f}"
        w = "?" if L.get("week") is None else ("0" if (L.get("week_reset") or 1e18) <= now else f"{L['week']:.0f}")
        star = "" if L["src"] == "live" else "~"
        return f"{mark} {name} · 5г {star}{f}% · тиж {star}{w}%"[:60]
    return f"{mark} {name} · немає даних"


def edit_plain(mid, text, rows):
    r = tg("editMessageText", {"chat_id": CHAT_ID, "message_id": mid, "text": text,
                               "reply_markup": {"inline_keyboard": rows}}, timeout=15)
    return r.get("ok")


def new_menu():
    accs = load_accounts()
    lims = all_limits(accs)
    rows = [[{"text": acct_label(e, act, ok, lims[u]), "callback_data": f"a:{short(u)}"}] for u, e, d, act, ok in accs]
    return "Під яким акаунтом запустити сесію?", rows


def cmd_new(mid=None):
    try:
        text, rows = new_menu()
    except Exception:
        reply_temp("Не вдалося прочитати список акаунтів.", html=False)
        return
    if mid and edit_plain(mid, text, rows):
        return
    replace_slot("newmenu", reply(text, rows, html=False))  # one /new menu: new replaces old


def pick_folder(ah, mid=None):
    acc = [a for a in load_accounts() if short(a[0]) == ah]
    if len(acc) != 1:
        reply_temp("Такого акаунта немає.", html=False)
        return
    if not acc[0][4]:
        reply_temp("🔴 Логін цього акаунта прострочений. Увійди в цей акаунт на Mac (меню додатка → Акаунти) і повтори.", html=False)
        return
    lim = get_limits(acc[0][0], acc[0][2])
    if lim.get("dead"):
        reply_temp("🔴 Логін цього акаунта прострочений. Увійди в цей акаунт на Mac (меню додатка → Акаунти) і повтори.", html=False)
        return
    why = limit_block(lim)
    if why:
        reply_temp(f"🚫 {acc[0][1]}: {why}. Сесію не запускаю.", html=False)
        return
    rows = [[{"text": n, "callback_data": f"n:{ah}:{short(n)}"}] for n in project_dirs()]
    rows.append([{"text": "⬅ Назад", "callback_data": "b"}])
    text = f"{acc[0][1]}\nДе запустити сесію?"
    if mid and edit_plain(mid, text, rows):
        return
    reply(text, rows, html=False)


def open_window(sess):
    """Open a Terminal.app window attached to the tmux session so it is visible on the Mac screen."""
    script = ['tell application "Terminal"', 'activate',
              f'do script "{config.TMUX} attach -t {sess}"', 'end tell']
    args = ["osascript"]
    for l in script:
        args += ["-e", l]
    try:
        return subprocess.run(args, capture_output=True, timeout=15).returncode == 0
    except Exception:
        return False


def start_session(ah, h, mid=None):
    match = [n for n in project_dirs() if short(n) == h]
    acc = [a for a in load_accounts() if short(a[0]) == ah]
    if len(match) != 1 or len(acc) != 1:
        reply_temp("Такої папки чи акаунта немає в білому списку.")
        return
    if not acc[0][4]:
        reply_temp("🔴 Логін цього акаунта прострочений.", html=False)
        return
    name = match[0]
    uid, email, cfg, active, _ = acc[0]
    why = limit_block(get_limits(uid, cfg))
    if why:
        reply_temp(f"🚫 {email}: {why}. Сесію не запускаю.", html=False)
        return
    if mid:
        tg("deleteMessage", {"chat_id": CHAT_ID, "message_id": mid}, timeout=10)
    path = os.path.join(ROOT, name)
    sess = "cc-" + re.sub(r"[^A-Za-z0-9_-]", "", name) + "-" + time.strftime("%H%M%S")
    cmd = ["new-session", "-d", "-s", sess, "-c", path, "-x", "200", "-y", "50"]
    if cfg:
        cmd += ["-e", f"CLAUDE_CONFIG_DIR={cfg}"]
        cmd += ["claude", "--settings", config.HOOKS_SETTINGS]
    else:
        cmd += ["claude"]
    rc, _ = tmux(*cmd)
    if rc != 0:
        reply_temp("Не вдалося запустити tmux-сесію.")
        return
    opened = open_window(sess)
    note = "Вікно відкрито на Mac." if opened else f"Вікно не відкрилось (дозволь керування Terminal на Mac). Вручну: <code>tmux attach -t {sess}</code>"
    rc, out = tmux("list-panes", "-t", sess, "-F", "#{pane_id}")
    pane = out.split()[0] if out.split() else ""
    ACTIVE["pane"] = pane or ACTIVE["pane"]
    time.sleep(3)  # let claude draw its first screen; launch info is merged into that single screen message
    send_screen(pane, extra=f"🚀 Запущено · {html_escape(email)}\n{note}\n")


def pane_status(pane):
    scr = capture(pane, 15).lower()
    if "esc to interrupt" in scr:
        return "⚙️ працює"
    if re.search(r"\n\s*[❯›>]?\s*1\.\s", scr) and ("do you want" in scr or "proceed" in scr or "enter to confirm" in scr):
        return "❓ чекає вибору"
    return "💤 чекає на тебе"


def sessions_view():
    rc, out = tmux("list-panes", "-a", "-F", "#{session_name}\t#{pane_id}\t#{pane_current_path}")
    rows, lines = [], []
    for l in out.splitlines():
        sn, p, path = (l.split("\t") + ["", "", ""])[:3]
        if not sn.startswith("cc-"):
            continue
        t = sn.rsplit("-", 1)[-1]
        t = f"{t[:2]}:{t[2:4]}" if re.match(r"^\d{6}$", t) else ""
        nm = f"{os.path.basename(path)} {t}".strip()
        lines.append(f"• {html_escape(nm)} · {pane_status(p)} · {p}")
        rows.append([{"text": f"📺 {nm}", "callback_data": f"s:{p}"},
                     {"text": "❌ Закрити", "callback_data": f"x:{p}"}])
    if not lines:
        return "Активних сесій немає.", None
    return "\n".join(["<b>Сесії</b>"] + lines), rows


def cmd_sessions(mid=None):
    text, rows = sessions_view()
    if not rows and not mid:  # nothing to manage: a short-lived note, not a list that stays
        delete_messages(msgstore.take("sessions"))
        reply_temp(text)
        return
    if mid:
        r = tg("editMessageText", {"chat_id": CHAT_ID, "message_id": mid, "text": text, "parse_mode": "HTML",
                                   "reply_markup": {"inline_keyboard": rows or []}}, timeout=15)
        if r.get("ok"):
            return
    replace_slot("sessions", reply(text, rows))  # one /sessions list: new replaces old


def confirm_close(pane, mid):
    if not valid_pane(pane):
        reply_temp("Сесії вже немає.")
        return
    rc, name = tmux("display-message", "-p", "-t", pane, "#{pane_current_path}")
    text = f"Закрити сесію {os.path.basename(name.strip())} ({pane})? Незбережена робота Claude буде втрачена."
    rows = [[{"text": "✅ Так, закрити", "callback_data": f"xy:{pane}"}, {"text": "↩ Скасувати", "callback_data": "ls"}]]
    if not (mid and edit_plain(mid, text, rows)):
        reply(text, rows, html=False)


def do_close(pane, mid):
    if valid_pane(pane):
        rc, sn = tmux("display-message", "-p", "-t", pane, "#{session_name}")
        sn = sn.strip()
        if sn.startswith("cc-"):
            tmux("kill-session", "-t", sn)
            for slot in ("screen", "notify", "summary"):
                delete_messages(msgstore.take(f"{slot}:{pane}"), timeout=10)
    cmd_sessions(mid)


ACTIVE = {"pane": None}  # plain text (no reply) goes to this session


def pane_title(pane):
    rc, out = tmux("display-message", "-p", "-t", pane, "#{session_name}\t#{pane_current_path}")
    sn, _, path = out.strip().partition("\t")
    t = sn.rsplit("-", 1)[-1]
    t = f" {t[:2]}:{t[2:4]}" if re.match(r"^\d{6}$", t) else ""
    return f"{os.path.basename(path)}{t}"


def screen_payload(pane, extra=""):
    raw = capture(pane, 60)
    tail = "\n".join(clean_screen(raw).splitlines()[-30:]) or "(порожньо)"
    st = pane_status(pane)
    head = (f"▶ <b>{html_escape(pane_title(pane))}</b> · {st} (сюди йде твій текст)\n" if ACTIVE["pane"] == pane
            else f"<b>{html_escape(pane_title(pane))}</b> · {st}\n")
    text = compose(extra + head, tail, FOOTER.format(pane), pre=True, keep_end=True)
    kb = [[{"text": "⏎ Enter", "callback_data": f"k:{pane}:enter"},
           {"text": "⎋ Esc", "callback_data": f"k:{pane}:esc"},
           {"text": "🔄", "callback_data": f"s:{pane}"}],
          [{"text": "📄 Остання відповідь повністю", "callback_data": f"r:{pane}"}]]
    return text, kb


def send_screen(pane, current_mid=None, extra=""):
    if not valid_pane(pane):
        reply_temp("Сесії вже немає.")
        return
    ACTIVE["pane"] = pane
    text, kb = screen_payload(pane, extra)
    old = msgstore.get(f"screen:{pane}")
    last = old[0] if old else None
    if current_mid is not None and current_mid == last:
        r = tg("editMessageText", {"chat_id": CHAT_ID, "message_id": last, "text": text, "parse_mode": "HTML",
                                   "reply_markup": {"inline_keyboard": kb}}, timeout=15)
        if r.get("ok") or "not modified" in str(r.get("description", "")):
            return
    r = send_html(text, kb, timeout=15)
    replace_slot(f"screen:{pane}", r)  # one screen per session


def send_full_answer(pane):
    if not valid_pane(pane):
        reply_temp("Сесії вже немає.")
        return
    try:
        m = json.load(open(pane_map_path(pane)))
        rc, cur = tmux("display-message", "-p", "-t", pane, "#{pane_current_path}")
        if os.path.realpath(m.get("cwd", "")) != os.path.realpath(cur.strip()):
            raise ValueError("stale")
        text = last_assistant_text(m["transcript"])
    except Exception:
        text = ""
    if not text:
        reply_temp("Ще немає відповіді для цієї сесії (з'явиться після першого повідомлення в ній).", html=False)
        return
    parts = split_text(text[:20000])
    for i, part in enumerate(parts):
        last = i == len(parts) - 1
        r = send_html(compose(f"<b>{html_escape(pane_title(pane))}</b> — відповідь ({i + 1}/{len(parts)})\n\n" if i == 0 else "", part,
                              FOOTER.format(pane) if last else "", limit=4000), timeout=15)
        msgstore.expire_in(mids_of(r), TTL_ANSWER)  # full answers are read once, then vanish


def send_key(pane, key):
    if not valid_pane(pane) or key not in KEYS:
        reply_temp("Сесії вже немає.")
        return False
    tmux("send-keys", "-t", pane, KEYS[key])
    return True


def send_text(pane, text, mid=None):
    if not valid_pane(pane):
        reply_temp("Сесії вже немає.")
        return
    ACTIVE["pane"] = pane
    rc, _ = tmux("send-keys", "-t", pane, "-l", "--", text)
    if rc != 0:
        reply_temp("❌ Не вдалося надіслати текст у сесію.", html=False)
        return
    time.sleep(0.4)
    tmux("send-keys", "-t", pane, "Enter")
    delete_messages(msgstore.take(f"notify:{pane}"), timeout=10)  # the pending action was answered
    if mid:
        tg("setMessageReaction", {"chat_id": CHAT_ID, "message_id": mid, "reaction": [{"type": "emoji", "emoji": "👍"}]}, timeout=10)
    time.sleep(2.5)
    send_screen(pane)


KNOWN_COMMANDS = ("/new", "/sessions", "/accounts", "/stats", "/help", "/start")


def handle(u):
    if "callback_query" in u:
        q = u["callback_query"]
        if q.get("from", {}).get("id") != CHAT_ID:
            return
        d = q.get("data", "")
        parts = d.split(":")
        toast = {"callback_query_id": q["id"]}
        if parts[0] == "k" and len(parts) == 3:
            toast["text"] = "✔ Надіслано: " + parts[2]
        tg("answerCallbackQuery", toast, timeout=10)
        cmid = q.get("message", {}).get("message_id")
        if parts[0] == "a" and len(parts) == 2:
            pick_folder(parts[1], cmid)
        elif d == "b":
            cmd_new(cmid)
        elif parts[0] == "n" and len(parts) == 3:
            start_session(parts[1], parts[2], cmid)
        elif d == "dm":
            tg("deleteMessage", {"chat_id": CHAT_ID, "message_id": cmid}, timeout=10)
        elif d == "ls":
            cmd_sessions(cmid)
        elif parts[0] == "x" and len(parts) == 2:
            confirm_close(parts[1], cmid)
        elif parts[0] == "xy" and len(parts) == 2:
            do_close(parts[1], cmid)
        elif parts[0] == "r" and len(parts) == 2:
            send_full_answer(parts[1])
        elif parts[0] == "s" and len(parts) == 2:
            send_screen(parts[1], q.get("message", {}).get("message_id"))
        elif parts[0] == "k" and len(parts) == 3:
            m = q.get("message", {})
            mid = m.get("message_id")
            if mid in DONE:
                return
            DONE.append(mid)
            del DONE[:-200]
            pending = msgstore.take(f"notify:{parts[1]}")  # any answer from this chat resolves the pending action
            delete_messages(pending, timeout=10)
            if mid not in pending:
                tg("editMessageReplyMarkup", {"chat_id": CHAT_ID, "message_id": mid,
                                              "reply_markup": {"inline_keyboard": []}}, timeout=10)
            if send_key(parts[1], parts[2]):
                ACTIVE["pane"] = parts[1]
                time.sleep(2.5)
                send_screen(parts[1])
        return
    m = u.get("message")
    if not m or m.get("from", {}).get("id") != CHAT_ID or m.get("chat", {}).get("id") != CHAT_ID:
        return
    text = m.get("text", "")
    rt = m.get("reply_to_message")
    if rt and rt.get("from", {}).get("is_bot") and text:
        mm = re.search(r"⌗ (%\d+) · reply[^\n]*\s*\Z", rt.get("text", ""))
        if mm:
            send_text(mm.group(1), text, m.get("message_id"))
        else:
            reply_temp("Не бачу, до якої сесії це відноситься.", html=False)
        return
    cmd = text.split()[0].split("@")[0] if text.startswith("/") and text.split() else ""
    if cmd in KNOWN_COMMANDS and m.get("message_id"):  # our own commands are noise once handled; other text stays
        delete_messages([m["message_id"]], timeout=10)
    if text.startswith("/stats"):
        threading.Thread(target=cmd_stats, daemon=True).start()
    elif text.startswith("/accounts"):
        cmd_accounts()
    elif text.startswith("/new"):
        cmd_new()
    elif text.startswith("/sessions"):
        cmd_sessions()
    elif text and not text.startswith("/") and ACTIVE["pane"]:
        send_text(ACTIVE["pane"], text, m.get("message_id"))
    elif text and not text.startswith("/"):
        reply_temp("Немає активної сесії. Відкрий її: /sessions → 📺 (або /new). Потім просто пиши текст.", html=False)
    elif text.startswith("/start") or text.startswith("/help"):
        reply_temp("\n".join(f"/{c['command']} — {c['description']}" for c in COMMANDS) + "\n\nПросто пиши текст: він піде в активну сесію (▶ на екрані). Reply на повідомлення з ⌗ %N = текст у конкретну сесію.", html=False)


QUIET_FROM, QUIET_TO = 22, 8  # no reminders from 22:00 until 08:00


def is_quiet(hour):
    return hour >= QUIET_FROM or hour < QUIET_TO


def reminder_tick():
    text, rows = sessions_view()
    if not rows:
        delete_messages(msgstore.take("reminder"), timeout=10)
        return
    text = text.replace("<b>Сесії</b>", "⏰ <b>Відкриті сесії. Чи можна якусь закрити?</b>", 1)
    rows.append([{"text": "🙈 Залишити всі", "callback_data": "dm"}])
    r = send_html(text, rows, timeout=15)
    replace_slot("reminder", r)  # one reminder at a time


def reminder_loop():
    while True:
        now = datetime.datetime.now()
        nxt = now.replace(minute=0, second=0, microsecond=0) + datetime.timedelta(hours=1)
        time.sleep(max(1, (nxt - datetime.datetime.now()).total_seconds()))
        try:
            if is_quiet(datetime.datetime.now().hour):
                delete_messages(msgstore.take("reminder"), timeout=10)  # nothing hangs around overnight
            else:
                reminder_tick()
        except Exception as e:
            print("reminder error:", type(e).__name__, flush=True)


COMMANDS = [
    {"command": "new", "description": "Нова сесія: акаунт і папка"},
    {"command": "sessions", "description": "Мої сесії: екран, статус, закрити"},
    {"command": "accounts", "description": "Ліміти акаунтів (5 год і тиждень)"},
    {"command": "stats", "description": "Токени й вартість (сьогодні, 7 і 30 днів)"},
    {"command": "help", "description": "Підказка"},
]


def main():
    tg("setMyCommands", {"commands": COMMANDS}, timeout=15)
    threading.Thread(target=reminder_loop, daemon=True).start()
    threading.Thread(target=janitor_loop, daemon=True).start()
    while True:
        r = tg("getUpdates", {"offset": -1, "timeout": 0}, timeout=15)
        if r.get("ok"):
            break
        time.sleep(5)
    offset = (r["result"][-1]["update_id"] + 1) if r.get("result") else 0
    while True:
        r = tg("getUpdates", {"offset": offset, "timeout": 50, "allowed_updates": ["message", "callback_query"]}, timeout=70)
        if not r.get("ok"):
            time.sleep(5)
            continue
        for u in r["result"]:
            offset = u["update_id"] + 1
            try:
                handle(u)
            except Exception as e:
                print("handler error:", type(e).__name__, flush=True)
                traceback.print_exc(file=sys.stdout)
                sys.stdout.flush()
                msgstore.expire_in(mids_of(tg("sendMessage", {"chat_id": CHAT_ID, "text": f"⚠️ Помилка бота: {type(e).__name__}. Деталі в bot.log"}, timeout=10)), TTL_INFO)


main()
