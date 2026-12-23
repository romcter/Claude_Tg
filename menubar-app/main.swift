import Cocoa
import SwiftUI
import IOKit.pwr_mgt
import Darwin

// Menu bar app controlling the Telegram bot via bot.sh. Never touches bot logic or secrets.

let home = NSHomeDirectory()
/// The bot runs from the app bundle (Contents/Resources/bot).
let botDir: String = {
    if let r = Bundle.main.resourcePath, FileManager.default.fileExists(atPath: r + "/bot/bot.py") { return r + "/bot" }
    return NSHomeDirectory() + "/Applications/Claude_Tg.app/Contents/Resources/bot"
}()
let botSh = botDir + "/bot.sh"
let appHome = home + "/Library/Application Support/Claude_Tg"
let pidFile = appHome + "/bot.pid"
let logFile = appHome + "/bot.log"
let keepAwakeKey = "keepAwake"
let keepScreenKey = "keepScreenOn"
/// Python shipped inside the bundle (Contents/Resources/python); falls back to Xcode's when running unbundled.
let pythonBin: String = {
    if let r = Bundle.main.resourcePath {
        let p = r + "/python/bin/python3"
        if FileManager.default.isExecutableFile(atPath: p) { return p }
    }
    return "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python"
}()
/// Helper scripts ship inside the bundle (Contents/Resources/bot, copied by build.sh).
/// When the binary runs unbundled (development), fall back to the project copy.
func helperScript(_ name: String) -> String {
    if let r = Bundle.main.resourcePath {
        let p = r + "/bot/" + name
        if FileManager.default.fileExists(atPath: p) { return p }
    }
    return home + "/Documents/my_app/Claude_Tg/app/bot/" + name
}
let accountsPy = helperScript("accounts.py")
let limitsPy = helperScript("limits.py")

/// Runs limits.py (read-only usage lookup). Returns (exit status, stdout).
func runLimits() -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: pythonBin)
    p.arguments = ["-B", "-I", limitsPy]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "") }
    DispatchQueue.global().asyncAfter(deadline: .now() + 60) { if p.isRunning { p.terminate() } }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
}

let statsPy = helperScript("stats.py")
let setupPy = helperScript("setup_telegram.py")

/// Runs setup_telegram.py. The token goes through stdin only (never argv). Returns the parsed JSON line.
func runSetup(_ cmd: String, input: String = "", timeout: Double = 30, holder: ((Process) -> Void)? = nil) -> [String: Any]? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: pythonBin)
    p.arguments = ["-B", "-I", setupPy, cmd]
    let inp = Pipe(), out = Pipe()
    p.standardInput = inp
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    holder?(p)
    inp.fileHandleForWriting.write(input.data(using: .utf8) ?? Data())
    try? inp.fileHandleForWriting.close()
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

/// Runs stats.py (reads only usage counters from transcripts). Returns (exit status, stdout).
func runStats(_ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: pythonBin)
    p.arguments = ["-B", "-I", statsPy] + args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "") }
    // Never hang the menu: stop a stuck stats run (e.g. DNS trouble while fetching prices).
    DispatchQueue.global().asyncAfter(deadline: .now() + 90) { if p.isRunning { p.terminate() } }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
}

/// Holds a helper process so a cancelled modal can stop it, even if it starts after the cancel.
final class ProcBox {
    private let lock = NSLock()
    private var p: Process?
    private var cancelled = false
    func set(_ x: Process) { lock.lock(); defer { lock.unlock() }; if cancelled { x.terminate() } else { p = x } }
    func cancel() { lock.lock(); defer { lock.unlock() }; cancelled = true; p?.terminate() }
}

/// Installs the hook entry point (it execs the bot code inside the bundle) into ~/.claude/hooks. Only differing files are copied, after a backup. Never restarts the bot.
func installBundledBot() {
    let fm = FileManager.default
    guard let res = Bundle.main.resourcePath, fm.fileExists(atPath: res + "/bot/bot.py") else { return }
    var jobs: [(String, String)] = []
    jobs.append((res + "/hooks/telegram-notify.sh", home + "/.claude/hooks/telegram-notify.sh"))
    // Copy only files that differ AND are not newer on disk (a newer deploy.sh result must not be rolled back).
    func mtime(_ p: String) -> Date? { (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date }
    let changed = jobs.filter { j in
        if fm.contentsEqual(atPath: j.0, andPath: j.1) { return false }
        if let s = mtime(j.0), let d = mtime(j.1), d > s { return false }
        return true
    }
    if changed.isEmpty { return }
    let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
    let bk = home + "/Library/Application Support/Claude_Tg/backups/" + f.string(from: Date())
    try? fm.createDirectory(atPath: bk, withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: home + "/.claude/hooks", withIntermediateDirectories: true)
    for (src, dst) in changed {
        if fm.fileExists(atPath: dst) { try? fm.copyItem(atPath: dst, toPath: bk + "/" + (dst as NSString).lastPathComponent) }
        let tmp = dst + ".new"
        try? fm.removeItem(atPath: tmp)
        guard (try? fm.copyItem(atPath: src, toPath: tmp)) != nil else { continue }
        if dst.hasSuffix(".sh") { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp) }
        _ = try? fm.replaceItemAt(URL(fileURLWithPath: dst), withItemAt: URL(fileURLWithPath: tmp))
    }
}

struct Account: Identifiable { let id: String; let name: String; let isDefault: Bool; let login: Bool; let active: Bool; let usable: Bool; let note: String }

/// Runs accounts.py (stdlib only, no secrets). Returns (exit status, stdout).
func runAccounts(_ args: [String]) -> (Int32, String) {
    let (st, out, _) = runAccountsFull(args)
    return (st, out)
}

func runAccountsFull(_ args: [String]) -> (Int32, String, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: pythonBin)
    p.arguments = ["-B", "-I", accountsPy] + args
    let out = Pipe()
    p.standardOutput = out
    let err = Pipe()
    p.standardError = err
    do { try p.run() } catch { return (-1, "", "") }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let edata = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let t = { (d: Data) in String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    return (p.terminationStatus, t(data), t(edata))
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model = AppModel()
    private var assertionID: IOPMAssertionID = 0     // idle-sleep assertion
    private var displayAssertionID: IOPMAssertionID = 0  // display-sleep assertion ("Не вимикати екран")
    private var sysAssertionID: IOPMAssertionID = 0  // system-sleep assertion (honoured on AC power)
    private var busy = false
    private var lastError = false
    private var timer: Timer?
    private var statsRunning = false
    private var limitsRunning = false
    private var loginProcess: Process?
    private var loginId: String?  // account the running authorization belongs to
    private var clickMonitor: Any?
    private var wizardOpen = false
    private var isPrimary = false  // false in a duplicate instance that quits at once (it must not stop the bot)

    func applicationDidFinishLaunching(_ n: Notification) {
        // Single instance only.
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me }
        if !others.isEmpty { NSApp.terminate(nil); return }
        isPrimary = true

        model.act = Actions(
            start: { [weak self] in self?.run("start") },
            stop: { [weak self] in self?.run("stop") },
            restart: { [weak self] in self?.run("restart") },
            toggleAwake: { [weak self] in guard let s = self else { return }; s.setAwake(!s.isAwake, userChoice: true) },
            toggleScreen: { [weak self] in guard let s = self else { return }; s.setScreenOn(s.displayAssertionID == 0, userChoice: true) },
            showLog: { [weak self] in self?.showLog() },
            quit: { NSApp.terminate(nil) },
            addAccount: { [weak self] in self?.addAccount() },
            importAccounts: { [weak self] in self?.importAccounts() },
            setupTelegram: { [weak self] in self?.setupTelegram() },
            login: { [weak self] id in self?.openLogin(id) },
            removeAccount: { [weak self] id in self?.removeAccount(id) },
            useAccount: { [weak self] id in self?.useAccount(id) },
            refreshLimits: { [weak self] in self?.loadAccounts(); self?.refreshLimits() })

        let host = NSHostingController(rootView: PanelView(model: model))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.behavior = .transient
        popover.delegate = self
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            if self?.popover.isShown == true { self?.popover.performClose(nil) }
        }
        popover.animates = true
        if let b = item.button {
            b.target = self
            b.action = #selector(togglePopover(_:))
            b.sendAction(on: [.leftMouseUp])
        }

        installBundledBot()
        installEditMenu()
        if UserDefaults.standard.bool(forKey: keepAwakeKey) { setAwake(true) }
        if UserDefaults.standard.bool(forKey: keepScreenKey) { setScreenOn(true) }
        refreshConfigured()
        if !model.configured {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.setupTelegram() }
        }
        refresh()
        loadAccounts()
        refreshStats()
        refreshLimits()
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.refreshStats(); self?.refreshLimits() }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }

        // Auto-start the bot on app launch if it is not running.
        if !isRunning() { run("start") }
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown { popover.performClose(sender); return }
        guard let b = item.button else { return }
        refresh(); loadAccounts(); refreshStats(); refreshLimits()
        model.tab = 0
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        // A click anywhere outside the app (other app, other display, desktop) closes the panel.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.popover.performClose(nil)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
    }

    // MARK: bot state (bot.pid is the source of truth)
    private func botPid() -> pid_t? {
        guard let s = try? String(contentsOfFile: pidFile, encoding: .utf8),
              let p = pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return p
    }
    private func alive(_ p: pid_t) -> Bool {
        // Guard against pid 0/negative and pid reuse: the process must be a Python binary.
        guard p > 1, kill(p, 0) == 0 else { return false }
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(p, &buf, UInt32(buf.count)) > 0 else { return false }
        return URL(fileURLWithPath: String(cString: buf)).lastPathComponent.lowercased().hasPrefix("python")
    }
    private func isRunning() -> Bool { botPid().map(alive) ?? false }

    private func run(_ cmd: String) {
        if busy { return }
        if cmd != "stop" && !model.configured { setupTelegram(); return }
        busy = true
        refresh()
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [botSh, cmd]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            var failed = false
            do { try p.run(); p.waitUntilExit(); failed = p.terminationStatus != 0 } catch { failed = true }
            DispatchQueue.main.async { self.busy = false; self.lastError = failed; self.refresh() }
        }
    }

    private func refresh() {
        let running = isRunning()
        let awake = isAwake
        model.running = running
        model.pid = running ? botPid() : nil
        model.busy = busy
        model.lastError = lastError
        model.awake = awake
        model.screenOn = displayAssertionID != 0
        if let b = item.button {
            b.image = statusImage(running: running, awake: awake)
            b.imagePosition = .imageOnly
            b.title = ""
            b.toolTip = busy ? "Бот: виконується…" : (running ? "Бот працює" : "Бот зупинено")
        }
    }

    /// Menu bar icon of constant width: just the plane; "keep awake" adds a small dot in its
    /// corner instead of extra content, so toggling never shifts the icon or its popover.
    private func statusImage(running: Bool, awake: Bool) -> NSImage {
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let plane = NSImage(systemSymbolName: running ? "paperplane.fill" : "paperplane", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        let w: CGFloat = 20, h: CGFloat = 18
        let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
            if let p = plane {
                p.draw(in: NSRect(x: (w - p.size.width) / 2, y: (h - p.size.height) / 2, width: p.size.width, height: p.size.height))
            }
            if awake {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: w - 6, y: 0.5, width: 5.5, height: 5.5)).fill()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = awake ? "Claude_Tg, не засинати" : "Claude_Tg"
        return img
    }

    // MARK: stats
    private func refreshStats() {
        if statsRunning { return }
        statsRunning = true
        DispatchQueue.global().async {
            let (st, out) = runStats(["today-cost"])
            DispatchQueue.main.async { self.statsRunning = false; self.model.todayCost = st == 0 ? out : nil }
        }
    }

    private func refreshLimits() {
        if limitsRunning { return }
        limitsRunning = true
        model.limitsLoading = true
        DispatchQueue.global().async {
            let (st, out) = runLimits()
            var map: [String: Limits] = [:]
            if st == 0, let d = out.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
                for r in arr {
                    guard let id = r["id"] as? String else { continue }
                    let n = { (k: String) -> Double? in (r[k] as? NSNumber)?.doubleValue }
                    map[id] = Limits(five: n("five"), fiveReset: n("five_reset"), week: n("week"), weekReset: n("week_reset"),
                                     dead: r["dead"] as? Bool ?? false,
                                     staleMinutes: r["src"] as? String == "snap" ? (r["age"] as? NSNumber)?.intValue : nil)
                }
            }
            DispatchQueue.main.async { self.limitsRunning = false; self.model.limitsLoading = false; if st == 0 { self.model.limits = map } }
        }
    }

    // MARK: accounts
    private func loadAccounts() {
        DispatchQueue.global().async {
            _ = runAccounts(["autoname"])  // give generic names an email-based label
            let (st, out) = runAccounts(["json"])
            var list: [Account] = []
            if st == 0, let d = out.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
                list = arr.compactMap { a in
                    guard let id = a["id"] as? String, let name = a["name"] as? String else { return nil }
                    return Account(id: id, name: name, isDefault: a["default"] as? Bool ?? false, login: a["login"] as? Bool ?? false, active: a["active"] as? Bool ?? false, usable: a["usable"] as? Bool ?? true, note: a["note"] as? String ?? "")
                }
            }
            let ordered = list.filter { $0.active } + list.filter { !$0.active }  // active account first
            DispatchQueue.main.async { self.model.accounts = ordered; self.model.accountsFailed = st != 0 }
        }
    }

    // MARK: Telegram setup wizard

    private func refreshConfigured() {
        let r = runSetup("status")
        model.configured = (r?["configured"] as? Bool) ?? false
    }

    /// Minimal main menu so Cmd+V/C/X/A work in text fields (a menu bar app has none by default).
    private func installEditMenu() {
        let main = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem()
        main.addItem(appItem); main.addItem(editItem)
        let m = NSMenu(title: "Edit")
        m.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        m.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        m.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        m.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = m
        NSApp.mainMenu = main
    }

    private var wizardRestoreBot = false
    private var currentBox: ProcBox?

    /// Runs `work` off the main thread behind a modal with a Cancel button. Returns (cancelled, result).
    private func modalWork(_ title: String, _ text: String, _ work: @escaping (ProcBox) -> [String: Any]?) -> (Bool, [String: Any]?) {
        let box = ProcBox()
        currentBox = box
        var done = false, modalEnded = false
        var result: [String: Any]?
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "Скасувати")
        DispatchQueue.global().async {
            let r = work(box)
            DispatchQueue.main.async {
                if modalEnded { return }
                done = true; result = r
                NSApp.abortModal()
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
        modalEnded = true
        currentBox = nil
        if !done { box.cancel(); return (true, nil) }
        return (false, result)
    }

    private func setupErrorText(_ e: Any?) -> String {
        switch e as? String {
        case "format": return "Це не схоже на токен. Він має вигляд 123456789:AAH… (цифри, двокрапка, літери)."
        case "rejected": return "Telegram не прийняв цей токен. Скопіюйте його з BotFather ще раз."
        case "timeout": return "Команду /start не отримано за 2 хвилини. Спробуйте ще раз."
        case "conflict": return "Цей токен уже використовує інша програма. Зупиніть її й спробуйте ще раз."
        case "webhook": return "Для цього бота налаштований вебхук: його використовує інший сервіс, і я його не чіпаю. Створіть нового бота в BotFather."
        default: return "Помилка звʼязку з Telegram. Перевірте інтернет і спробуйте ще раз."
        }
    }

    private func setupTelegram() {
        if wizardOpen { return }
        if busy { alert("Зачекайте", "Бот зараз запускається або зупиняється. Спробуйте за кілька секунд."); return }
        wizardOpen = true
        defer { wizardOpen = false }
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)

        // Step 1: token
        let a = NSAlert()
        a.messageText = "Підключення Telegram-бота"
        a.informativeText = """
        1. У Telegram відкрийте @BotFather і надішліть /newbot.
        2. Придумайте імʼя та username бота (має закінчуватись на bot).
        3. BotFather пришле токен виду 123456789:AAH… Скопіюйте його й вставте нижче.

        Токен зберігається лише на цьому Mac у файлі з правами тільки для вас.
        """
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "Токен від BotFather"
        // Prefill the saved token so it can be checked or kept as is.
        if let cur = runSetup("current", timeout: 10)?["token"] as? String { field.stringValue = cur }
        a.accessoryView = field
        a.addButton(withTitle: "Далі")
        a.addButton(withTitle: "Скасувати")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let token = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty { alert("Поле порожнє", "Вставте токен від BotFather."); return }

        // Step 2: validate (getMe), off the main thread
        let (c1, v) = modalWork("Перевіряю токен…", "Звʼязуюсь з Telegram.") { b in
            runSetup("validate", input: token + "\n", timeout: 25, holder: b.set)
        }
        if c1 { return }
        guard let v = v, (v["ok"] as? Bool) == true else {
            alert("Токен не підійшов", setupErrorText(v?["error"]))
            return
        }
        let username = (v["username"] as? String) ?? ""

        // Step 3: stop our bot (two consumers of one token conflict); wait for "/start <code>" via a deep link
        wizardRestoreBot = isRunning() && model.configured
        runBotSh("stop")
        defer { if wizardRestoreBot { wizardRestoreBot = false; run("start") } }  // back on cancel/error
        let code = String((0..<12).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        let link = "https://t.me/\(username)?start=\(code)"
        if let u = URL(string: link) { NSWorkspace.shared.open(u) }
        let (c2, r) = modalWork("Знайдено бота @\(username)",
            "У Telegram відкрилась розмова з ботом: натисніть «Start» (або «Запустити»). Чекаю до 2 хвилин.\n\nЯкщо нічого не відкрилось, відкрийте це посилання самі:\n\(link)") { b in
            runSetup("pair", input: token + "\n" + code + "\n", timeout: 200, holder: b.set)
        }
        if c2 { return }
        guard let r = r, (r["ok"] as? Bool) == true, let chat = r["chat_id"] as? Int else {
            alert("Не вдалося підключити", setupErrorText(r?["error"]))
            return
        }

        // Step 4: confirm who was paired
        let name = (r["name"] as? String) ?? "?"
        let c = NSAlert()
        c.messageText = "Підключити цей акаунт?"
        c.informativeText = "Бот писатиме і слухатиметься лише: \(name) (id \(chat)).\n\nЯкщо це не ви, натисніть «Скасувати»."
        c.addButton(withTitle: "Підключити")
        c.addButton(withTitle: "Скасувати")
        NSApp.activate(ignoringOtherApps: true)
        guard c.runModal() == .alertFirstButtonReturn else { return }

        // Step 5: save and start
        let payload = (try? JSONSerialization.data(withJSONObject: ["token": token, "chat_id": chat])).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        guard let s = runSetup("save", input: payload), (s["ok"] as? Bool) == true else {
            alert("Не вдалося зберегти", "Не вдалося записати налаштування. Перевірте вільне місце й права на папку ~/.claude.")
            return
        }
        refreshConfigured()
        wizardRestoreBot = false
        run("start")
        alert("Готово", "Telegram підключено. Бот запускається, і ви отримаєте від нього повідомлення.")
    }

    /// Blocking bot.sh call for use inside the wizard.
    private func runBotSh(_ cmd: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [botSh, cmd]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        refresh()
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    /// Finds the claude binary (a GUI app has a minimal PATH).
    private func claudePath() -> String? {
        let fm = FileManager.default
        if let o = ProcessInfo.processInfo.environment["CCTB_CLAUDE"], fm.isExecutableFile(atPath: o) { return o }
        let c = ["/opt/homebrew/bin/claude", "/usr/local/bin/claude", home + "/.local/bin/claude", home + "/.claude/local/claude"]
        if let f = c.first(where: { fm.isExecutableFile(atPath: $0) }) { return f }
        // npm/nvm/volta installs live on the user's shell PATH, which a GUI app does not inherit: ask the user's shell
        // (interactive, so ~/.zshrc is read too). Output goes to a file: a background job holding a pipe cannot stall us.
        // Call this off the main thread.
        let shell = fm.isExecutableFile(atPath: ProcessInfo.processInfo.environment["SHELL"] ?? "") ? ProcessInfo.processInfo.environment["SHELL"]! : "/bin/zsh"
        let tmp = NSTemporaryDirectory() + "cctb-claude-\(ProcessInfo.processInfo.processIdentifier)"
        fm.createFile(atPath: tmp, contents: nil, attributes: [.posixPermissions: 0o600])
        defer { try? fm.removeItem(atPath: tmp) }
        guard let fh = FileHandle(forWritingAtPath: tmp) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-l", "-i", "-c", "command -v claude"]
        p.standardOutput = fh; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let pid = p.processIdentifier
        let killer = DispatchWorkItem { if p.isRunning { p.terminate(); usleep(500_000); if p.isRunning { kill(pid, SIGKILL) } } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: killer)
        p.waitUntilExit(); killer.cancel()
        try? fh.close()
        let text = (try? String(contentsOfFile: tmp, encoding: .utf8)) ?? ""
        let path = text.split(separator: "\n").map(String.init).last { $0.hasPrefix("/") } ?? ""
        return fm.isExecutableFile(atPath: path) ? path : nil
    }

    /// Writes a tiny helper that opens a URL in Chrome (falls back to the default browser).
    private func browserHelper() -> String? {
        let dir = home + "/Library/Application Support/Claude_Tg"
        let path = dir + "/open-chrome.sh"
        let body = "#!/bin/bash\n/usr/bin/open -a \"Google Chrome\" \"$1\" 2>/dev/null || /usr/bin/open \"$1\"\n"
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try body.write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
            return path
        } catch { return nil }
    }

    /// Runs `claude auth login` for the account in the background; Chrome opens the sign-in page.
    /// No Terminal and no Automation permission needed.
    private func openLogin(_ id: String) {
        // A new click replaces any authorization still waiting in the background.
        if let p = loginProcess, p.isRunning { p.terminate() }
        currentBox?.cancel()
        if wizardRestoreBot {  // quit during the wizard: bring the stopped bot back
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [botSh, "start"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
        DispatchQueue.global().async {
            guard let claude = self.claudePath(), let helper = self.browserHelper() else {
                DispatchQueue.main.async { self.alert("Не вдалося почати авторизацію", "Не знайдено програму claude. Встановіть Claude Code.") }
                return
            }
            let (st, dir) = runAccounts(["config-dir", id])
            DispatchQueue.main.async {
                guard st == 0, !dir.isEmpty else { self.alert("Помилка", "Не вдалося підготувати авторизацію."); return }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: claude)
                p.arguments = ["auth", "login"]
                var env = ProcessInfo.processInfo.environment
                env["CLAUDE_CONFIG_DIR"] = dir
                env["BROWSER"] = helper
                p.environment = env
                p.standardInput = FileHandle.nullDevice
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                p.terminationHandler = { proc in
                    // Only a successful authorization is checked for duplicates (a replaced attempt exits non-zero).
                    guard proc.terminationStatus == 0 else {
                        DispatchQueue.main.async {
                            // Cancelled or timed out: an added account that never signed in is not kept.
                            // Skipped when the same account was simply restarted.
                            if self.loginId != id || self.loginProcess === proc { _ = runAccounts(["discard", id]) }
                            self.loadAccounts()
                        }
                        return
                    }
                    DispatchQueue.global().async {
                        let (_, result) = runAccounts(["reconcile", id])
                        DispatchQueue.main.async {
                            self.loadAccounts()
                            if result.hasPrefix("dup|") {
                                self.alert("Новий акаунт не додано", "Вхід виконано під акаунтом «\(result.dropFirst(4))», а він уже є в списку. Щоб додати інший, спершу вийдіть із claude.ai у браузері.")
                            }
                        }
                    }
                }
                do { try p.run() } catch { self.alert("Не вдалося почати авторизацію", "Помилка запуску claude."); return }
                self.loginProcess = p
                self.loginId = id
                // Safety net: do not leave the login process hanging forever.
                DispatchQueue.main.asyncAfter(deadline: .now() + 600) { if p.isRunning { p.terminate() } }
            }
        }
    }

    private func addAccount() {
        // No name prompt: the account is named after its email once authorization finishes.
        DispatchQueue.global().async {
            let (st, out, errText) = runAccountsFull(["add"])
            let id = out.split(separator: " ").first.map(String.init) ?? ""
            DispatchQueue.main.async {
                self.loadAccounts()
                if st == 0, !id.isEmpty { self.openLogin(id) }
                else if st == -1 { self.alert("Не вдалося додати", "Не вдалося запустити Python (потрібен Xcode).") }
                else { self.alert("Не вдалося додати", errText.isEmpty ? "Невідома помилка." : errText) }
            }
        }
    }

    private func removeAccount(_ id: String) {
        let name = model.accounts.first(where: { $0.id == id })?.name ?? "акаунт"
        NSApp.activate(ignoringOtherApps: true)
        let c = NSAlert()
        c.messageText = "Прибрати «\(name)» зі списку?"
        c.informativeText = "Акаунт зникне з бота й додатка. Вхід, папка й ключ у зв'язці ключів лишаються, нічого не видаляється. Додати його знову можна кнопкою «Додати»."
        c.addButton(withTitle: "Прибрати")
        c.addButton(withTitle: "Скасувати")
        guard c.runModal() == .alertFirstButtonReturn else { return }
        DispatchQueue.global().async {
            let (st, _, errText) = runAccountsFull(["remove", id])
            DispatchQueue.main.async {
                self.loadAccounts()
                if st != 0 { self.alert("Не вдалося прибрати", errText.isEmpty ? "Невідома помилка." : errText) }
            }
        }
    }

    private func useAccount(_ id: String) {
        DispatchQueue.global().async {
            let (st, out, errText) = runAccountsFull(["use", id])
            DispatchQueue.main.async {
                self.loadAccounts()
                if st != 0 { self.alert("Не вдалося переключити", errText.isEmpty ? "Невідома помилка." : errText) }
                else if out == "installed" {
                    self.alert("Перемикання налаштовано", "Відкрийте нове вікно термінала (один раз). Далі claude в будь-якій папці запускатиметься під вибраним акаунтом. Уже запущені сесії лишаються на своєму акаунті.")
                }
            }
        }
    }

    private func importAccounts() {
        DispatchQueue.global().async {
            let (st, out) = runAccounts(["import-ccswitch"])
            DispatchQueue.main.async {
                self.loadAccounts()
                if st != 0 { self.alert("Імпорт", "Не вдалося імпортувати.") }
                else if !out.isEmpty { self.alert("Імпорт", out) }
            }
        }
    }

    // MARK: actions
    private func showLog() {
        NSWorkspace.shared.open([URL(fileURLWithPath: logFile)],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    private var isAwake: Bool { assertionID != 0 || sysAssertionID != 0 }

    private func makeAssertion(_ type: String) -> IOPMAssertionID {
        var id: IOPMAssertionID = 0
        let r = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "Claude_Tg: keep Mac awake while bot sessions run" as CFString, &id)
        return r == kIOReturnSuccess ? id : 0
    }

    /// "Don't sleep": idle-sleep assertion always; the stronger system-sleep one is honoured on AC power
    /// (a closed lid on battery always sleeps the Mac, no app can prevent that).
    private func setAwake(_ on: Bool, userChoice: Bool = false) {
        if on {
            if assertionID == 0 { assertionID = makeAssertion("PreventUserIdleSystemSleep") }
            if sysAssertionID == 0 { sysAssertionID = makeAssertion("PreventSystemSleep") }
        } else {
            if assertionID != 0 { IOPMAssertionRelease(assertionID); assertionID = 0 }
            if sysAssertionID != 0 { IOPMAssertionRelease(sysAssertionID); sysAssertionID = 0 }
        }
        if userChoice { UserDefaults.standard.set(on, forKey: keepAwakeKey) }
        refresh()
    }

    /// "Don't turn off the display": a separate display-sleep assertion.
    private func setScreenOn(_ on: Bool, userChoice: Bool = false) {
        if on {
            if displayAssertionID == 0 { displayAssertionID = makeAssertion("PreventUserIdleDisplaySleep") }
        } else if displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID); displayAssertionID = 0
        }
        if userChoice { UserDefaults.standard.set(on, forKey: keepScreenKey) }
        refresh()
    }

    func applicationWillTerminate(_ n: Notification) {
        if let p = loginProcess, p.isRunning { p.terminate() }
        // Quitting the app stops the bot too; the next launch starts it again.
        if isPrimary {
            wizardRestoreBot = false
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [botSh, "stop"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
        if assertionID != 0 { IOPMAssertionRelease(assertionID) }
        if sysAssertionID != 0 { IOPMAssertionRelease(sysAssertionID) }
        if displayAssertionID != 0 { IOPMAssertionRelease(displayAssertionID) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
