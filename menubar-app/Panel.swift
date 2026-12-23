import SwiftUI

// Pop-over panel: "Керування" (bot, keep-awake, accounts) and "Статистика" tabs.

struct Actions {
    var start = {}, stop = {}, restart = {}, toggleAwake = {}, toggleScreen = {}, showLog = {}, quit = {}
    var addAccount = {}, importAccounts = {}, setupTelegram = {}
    var login: (String) -> Void = { _ in }
    var removeAccount: (String) -> Void = { _ in }
    var useAccount: (String) -> Void = { _ in }
    var refreshLimits = {}
}

struct Limits {
    let five: Double?, fiveReset: Double?, week: Double?, weekReset: Double?
    var dead = false               // the sign-in no longer works
    var staleMinutes: Int? = nil   // age of saved numbers shown when live ones are unavailable
}

/// Used share of a window right now; a window whose reset time has passed is empty again.
func usedNow(_ used: Double?, _ reset: Double?) -> Double? {
    guard let u = used else { return nil }
    if let r = reset, r <= Date().timeIntervalSince1970 { return 0 }
    return min(max(u, 0), 100)
}

final class AppModel: ObservableObject {
    @Published var limits: [String: Limits] = [:]
    @Published var running = false
    @Published var pid: Int32?
    @Published var busy = false
    @Published var lastError = false
    @Published var awake = false
    @Published var screenOn = false
    @Published var configured = true
    @Published var accounts: [Account] = []
    @Published var accountsFailed = false
    @Published var limitsLoading = false
    @Published var todayCost: String?
    @Published var tab = 0
    var act = Actions()

    /// The active account first, then by the 5-hour share left, largest first. Accounts with 10% of the
    /// week or less left go below the rest.
    var sortedAccounts: [Account] {
        accounts.enumerated().map { (i: $0.offset, a: $0.element, key: sortKey($0.element)) }
            .sorted { x, y in
                if x.a.active != y.a.active { return x.a.active }
                if x.key != y.key { return y.key.lexicographicallyPrecedes(x.key) }
                return x.i < y.i  // equal or unknown: keep the list order
            }
            .map { $0.a }
    }

    /// [has weekly reserve, 5-hour left, weekly left], in percent as shown in the row.
    /// Accounts that cannot be used or have no numbers go last.
    private func sortKey(_ a: Account) -> [Double] {
        let last: [Double] = [-1, -1, -1]
        guard a.login, a.usable, let l = limits[a.id], !l.dead else { return last }
        let five = usedNow(l.five, l.fiveReset).map { (100 - $0).rounded() }
        let week = usedNow(l.week, l.weekReset).map { (100 - $0).rounded() }
        if five == nil && week == nil { return last }
        // An unknown weekly figure does not count against the account.
        return [(week ?? 100) > 10 ? 1 : 0, five ?? -1, week ?? -1]
    }
}

struct CardBox<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.07)))
    }
}

/// "39хв", "20г 49хв", "1д 21г"
func remainingText(_ reset: Double?) -> String {
    guard let r = reset else { return "" }
    let s = Int(r - Date().timeIntervalSince1970)
    if s <= 0 { return "оновлено" }
    let m = s / 60, h = m / 60, d = h / 24
    if d > 0 { return "\(d)д \(h % 24)г" }
    if h > 0 { return "\(h)г \(m % 60)хв" }
    return "\(max(m, 1))хв"
}

/// "5 год 97% · 4г 26хв": the share that is left, coloured by how little of it remains.
struct LimitText: View {
    let title: String
    let used: Double?
    let reset: Double?

    var color: Color {
        guard let u = usedNow(used, reset) else { return .gray }
        return u >= 90 ? .red : (u >= 70 ? .orange : .green)
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(.secondary)
            Text(usedNow(used, reset).map { "\(Int((100 - $0).rounded()))%" } ?? "—")
                .fontWeight(.semibold).foregroundStyle(color)
            if let u = usedNow(used, reset), u > 0 {
                Text("· " + remainingText(reset)).foregroundStyle(.secondary)
            }
        }
        .font(.caption).monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A title with a small switch; the explanation shows on hover.
struct SwitchRow: View {
    let title: String, hint: String
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: Binding(get: { isOn }, set: { _ in toggle() }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .help(hint)
    }
}

struct PanelView: View {
    @ObservedObject var model: AppModel
    @StateObject private var dash = DashModel()

    var statusColor: Color { model.busy ? .orange : (model.running ? .green : .red) }
    var statusText: String {
        if model.busy { return "Виконується…" }
        if model.running { return "Бот працює" }
        return model.lastError ? "Бот зупинено (помилка)" : "Бот зупинено"
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("", selection: $model.tab) {
                Text("Керування").tag(0)
                Text("Статистика").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden()

            if model.tab == 0 { control } else { DashView(m: dash).frame(minHeight: 500) }
        }
        .padding(16)
        .frame(width: 460)
        .background(Color(red: 0.11, green: 0.11, blue: 0.125))
        .preferredColorScheme(.dark)
    }

    var control: some View {
        VStack(spacing: 12) {
            if !model.configured {
                CardBox {
                    HStack(spacing: 12) {
                        Text("✈️").font(.system(size: 22))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Telegram не налаштовано").font(.headline)
                            Text("Потрібен токен бота від @BotFather. Майстер проведе за кілька кроків.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Налаштувати…") { model.act.setupTelegram() }.buttonStyle(.borderedProminent)
                    }
                }
            }
            CardBox {
                HStack(spacing: 8) {
                    Circle().fill(statusColor).frame(width: 9, height: 9)
                    Text(statusText).font(.headline)
                    Spacer()
                    if model.running {
                        Button("Зупинити") { model.act.stop() }.disabled(model.busy)
                    } else {
                        Button("Запустити") { model.act.start() }.buttonStyle(.borderedProminent).disabled(model.busy)
                    }
                    Button("Перезапустити") { model.act.restart() }.disabled(model.busy)
                }
                .controlSize(.small)
                Divider()
                SwitchRow(title: "Не засинати",
                          hint: "Mac і бот працюють, екран може вимикатися. Закрита кришка ноутбука все одно присипляє його без живлення й монітора.",
                          isOn: model.awake, toggle: { model.act.toggleAwake() })
                SwitchRow(title: "Не вимикати екран",
                          hint: "Екран не гасне при бездіяльності. На батареї розряджає швидше.",
                          isOn: model.screenOn, toggle: { model.act.toggleScreen() })
                Divider()
                Button { model.tab = 1 } label: {
                    HStack {
                        Text("Витрати сьогодні")
                        Spacer()
                        Text(model.todayCost.map { "$\($0)" } ?? "—").fontWeight(.semibold).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Еквівалент цін API, а не реальні витрати за підписку")
            }

            CardBox {
                HStack {
                    Text("Акаунти").font(.headline)
                    Text("залишок лімітів").font(.caption).foregroundStyle(.secondary)
                    if model.limitsLoading {
                        ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 16, height: 16)
                    } else {
                        Button { model.act.refreshLimits() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .frame(width: 16, height: 16)
                            .help("Оновити ліміти всіх акаунтів")
                    }
                    Spacer()
                    Button { model.act.importAccounts() } label: { Label("Імпорт", systemImage: "square.and.arrow.down") }
                    Button { model.act.addAccount() } label: { Label("Додати", systemImage: "plus") }
                }
                .controlSize(.small)
                if model.accountsFailed {
                    Text("Не вдалося прочитати акаунти").font(.caption).foregroundStyle(.orange)
                }
                ScrollView {
                    VStack(spacing: 0) {
                        let accounts = model.sortedAccounts
                        ForEach(accounts) { a in
                            let dead = model.limits[a.id]?.dead ?? false
                            let signedIn = a.login && !dead
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Text(a.name).lineLimit(1)
                                    Spacer()
                                    if a.active {
                                        Label("Активний", systemImage: "checkmark.circle.fill")
                                            .font(.caption).foregroundStyle(.green)
                                    } else if signedIn && a.usable {
                                        Button("Переключитись") { model.act.useAccount(a.id) }
                                            .controlSize(.small)
                                            .buttonStyle(.bordered)
                                    }
                                    if !a.isDefault {
                                        if !signedIn && a.usable {
                                            Button("Потрібна авторизація") { model.act.login(a.id) }
                                                .controlSize(.small)
                                                .buttonStyle(.bordered)
                                                .tint(.red)
                                        }
                                        Menu {
                                            Button("Авторизувати заново") { model.act.login(a.id) }
                                            Button("Прибрати зі списку") { model.act.removeAccount(a.id) }
                                        } label: { Image(systemName: "ellipsis") }
                                            .menuStyle(.borderlessButton)
                                            .menuIndicator(.hidden)
                                            .fixedSize()
                                            .frame(width: 20)
                                    } else {
                                        Color.clear.frame(width: 20, height: 1)  // no menu: keep the buttons aligned
                                    }
                                }
                                if !a.note.isEmpty {
                                    Text(a.note).font(.caption).foregroundStyle(.red)
                                }
                                if dead {
                                    Text("вхід прострочений, увійдіть заново").font(.caption).foregroundStyle(.red)
                                } else if let l = model.limits[a.id] {
                                    if let m = l.staleMinutes {
                                        Text("дані \(m >= 60 ? "\(m / 60) год" : "\(m) хв") тому").font(.caption).foregroundStyle(.orange)
                                    }
                                    HStack(spacing: 14) {
                                        LimitText(title: "5 год", used: l.five, reset: l.fiveReset)
                                        LimitText(title: "Тиждень", used: l.week, reset: l.weekReset)
                                    }
                                }
                            }
                            .padding(.vertical, 7)
                            if a.id != accounts.last?.id { Divider() }
                        }
                    }
                }
                .frame(maxHeight: 460)
            }

            HStack {
                Button { model.act.showLog() } label: { Label("Лог", systemImage: "doc.text") }
                Button { model.act.setupTelegram() } label: { Label("Токен Telegram", systemImage: "key") }
                Spacer()
                Button { model.act.quit() } label: { Label("Вийти", systemImage: "power") }
                    .help("Вихід зупиняє бота")
            }
            .controlSize(.small)
        }
    }
}
