import SwiftUI

// Pop-over panel: "Керування" (bot, keep-awake, accounts) and "Статистика" tabs.

struct Actions {
    var start = {}, stop = {}, restart = {}, toggleAwake = {}, toggleScreen = {}, showLog = {}, quit = {}
    var addAccount = {}, importAccounts = {}, setupTelegram = {}
    var login: (String) -> Void = { _ in }
    var removeAccount: (String) -> Void = { _ in }
}

struct Limits {
    let five: Double?, fiveReset: Double?, week: Double?, weekReset: Double?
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
    @Published var todayCost: String?
    @Published var tab = 0
    var act = Actions()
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

struct LimitBar: View {
    let title: String
    let used: Double?
    let reset: Double?

    /// A window whose reset time has passed is empty again.
    var usedNow: Double? {
        guard let u = used else { return nil }
        if let r = reset, r <= Date().timeIntervalSince1970 { return 0 }
        return min(max(u, 0), 100)
    }
    var color: Color {
        guard let u = usedNow else { return .gray }
        return u >= 90 ? .red : (u >= 70 ? .orange : .green)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(usedNow.map { $0 >= 100 ? "вичерпано" : "лишилось \(Int((100 - $0).rounded()))%" } ?? "—")
                    .font(.caption.weight(.medium)).foregroundStyle(color)
            }
            ProgressView(value: (usedNow ?? 0) / 100).tint(color)
            Text(usedNow == 0 ? " " : remainingText(reset)).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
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

            if model.tab == 0 { control } else { DashView(m: dash).frame(minHeight: 560) }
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
                HStack(spacing: 10) {
                    Circle().fill(statusColor).frame(width: 12, height: 12)
                        .shadow(color: statusColor.opacity(0.7), radius: 4)
                    Text(statusText).font(.headline)
                    Spacer()
                    if model.running, let p = model.pid {
                        Text("pid \(p)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                HStack(spacing: 8) {
                    if model.running {
                        Button { model.act.stop() } label: { Label("Зупинити", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                            .disabled(model.busy)
                    } else {
                        Button { model.act.start() } label: { Label("Запустити", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).disabled(model.busy)
                    }
                    Button { model.act.restart() } label: { Label("Перезапустити", systemImage: "arrow.clockwise").frame(maxWidth: .infinity) }
                        .disabled(model.busy)
                }
                .controlSize(.large)
            }

            CardBox {
                HStack(spacing: 12) {
                    Text("☕").font(.system(size: 22))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Не засинати").font(.headline)
                        Text("Mac і бот працюють, екран може вимикатися. Закрита кришка ноутбука все одно присипляє його без живлення й монітора.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { model.awake }, set: { _ in model.act.toggleAwake() }))
                        .toggleStyle(.switch).labelsHidden()
                }
            }

            CardBox {
                HStack(spacing: 12) {
                    Text("🖥️").font(.system(size: 22))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Не вимикати екран").font(.headline)
                        Text("Екран не гасне при бездіяльності. На батареї розряджає швидше.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { model.screenOn }, set: { _ in model.act.toggleScreen() }))
                        .toggleStyle(.switch).labelsHidden()
                }
            }

            Button { model.tab = 1 } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Сьогодні").font(.callout).foregroundStyle(.secondary)
                        Text(model.todayCost.map { "$\($0)" } ?? "—").font(.system(size: 24, weight: .semibold))
                        Text("еквівалент цін API").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chart.bar.xaxis").font(.title2).foregroundStyle(.blue)
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.07)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            CardBox {
                HStack {
                    Text("Акаунти").font(.headline)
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
                        ForEach(model.accounts) { a in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Circle().fill(a.login ? Color.green : Color.red).frame(width: 9, height: 9)
                                    Text(a.name).lineLimit(1)
                                    Spacer()
                                    if !a.isDefault {
                                        Button(a.login ? "Авторизувати заново" : "Потрібна авторизація") { model.act.login(a.id) }
                                            .controlSize(.small)
                                            .buttonStyle(.bordered)
                                            .tint(a.login ? nil : .red)
                                        Button { model.act.removeAccount(a.id) } label: { Image(systemName: "trash") }
                                            .controlSize(.small)
                                            .buttonStyle(.bordered)
                                            .help("Прибрати зі списку")
                                    }
                                }
                                if let l = model.limits[a.id] {
                                    HStack(spacing: 14) {
                                        LimitBar(title: "5 годин", used: l.five, reset: l.fiveReset)
                                        LimitBar(title: "Тиждень", used: l.week, reset: l.weekReset)
                                    }
                                    .padding(.leading, 19)
                                }
                            }
                            .padding(.vertical, 7)
                            if a.id != model.accounts.last?.id { Divider() }
                        }
                    }
                }
                .frame(maxHeight: 300)
            }

            HStack {
                Button { model.act.showLog() } label: { Label("Лог", systemImage: "doc.text") }
                Button { model.act.setupTelegram() } label: { Label("Токен Telegram", systemImage: "key") }
                Spacer()
                Text("Вихід зупиняє бота").font(.caption2).foregroundStyle(.secondary)
                Button { model.act.quit() } label: { Label("Вийти", systemImage: "power") }
            }
            .controlSize(.small)
        }
    }
}
