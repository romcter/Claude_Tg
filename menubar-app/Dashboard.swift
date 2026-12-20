import SwiftUI
import Charts

// Usage dashboard window: cards + trend chart, data from `stats.py dashboard <range>`.

struct DashTotals: Decodable {
    let cost: Double, requests: Int, input: Int, output: Int
    let cache_creation: Int, cache_read: Int
    var tokens: Int { input + output + cache_creation + cache_read }
    var hitRate: Double {
        let d = Double(cache_read + cache_creation + input)
        return d > 0 ? Double(cache_read) / d : 0
    }
}
struct DashPoint: Decodable, Identifiable {
    let label: String, tokens: Int, requests: Int, cost: Double
    var id: String { label }
}
struct DashModelRow: Decodable, Identifiable {
    let model: String, tokens: Int, requests: Int, cost: Double
    var id: String { model }
}
struct DashData: Decodable {
    let totals: DashTotals
    let series: [DashPoint]
    let models: [DashModelRow]
    let priced: Bool
    let unpriced_tokens: Int?
}

func fmtTokens(_ n: Int) -> String {
    let d = Double(n)
    if d >= 1e9 { return String(format: "%.2fB", d / 1e9) }
    if d >= 1e6 { return String(format: "%.1fM", d / 1e6) }
    if d >= 1e3 { return String(format: "%.1fK", d / 1e3) }
    return "\(n)"
}
func fmtCost(_ c: Double) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.minimumFractionDigits = 2
    f.maximumFractionDigits = 2
    return "$" + (f.string(from: NSNumber(value: c)) ?? String(format: "%.2f", c))
}

final class DashModel: ObservableObject {
    enum Metric: String, CaseIterable { case tokens = "Токени", requests = "Запити", cost = "Вартість" }
    @Published var range = "today" { didSet { load() } }
    @Published var metric = Metric.tokens
    @Published var data: DashData?
    @Published var loading = false
    @Published var failed = false
    private var cache: [String: (Date, DashData)] = [:]
    private var generation = 0

    func load(force: Bool = false) {
        let r = range
        if !force, let c = cache[r], Date().timeIntervalSince(c.0) < 120 { generation += 1; loading = false; data = c.1; failed = false; return }
        loading = true
        generation += 1
        let gen = generation
        DispatchQueue.global().async {
            let (st, out) = runStats(["dashboard", r])
            let d = st == 0 ? try? JSONDecoder().decode(DashData.self, from: Data(out.utf8)) : nil
            DispatchQueue.main.async {
                guard gen == self.generation else { return }  // a newer request replaced this one
                self.loading = false
                if let d = d { self.cache[r] = (Date(), d); self.data = d; self.failed = false }
                else { self.failed = true }
            }
        }
    }
}

struct Card: View {
    let title: String, value: String, sub: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 28, weight: .semibold))
            Text(sub.isEmpty ? " " : sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.07)))
    }
}

struct DashView: View {
    @ObservedObject var m: DashModel
    let ranges = [("today", "Сьогодні"), ("7", "7 днів"), ("30", "30 днів"), ("all", "Усе")]

    func value(_ p: DashPoint) -> Double {
        switch m.metric { case .tokens: return Double(p.tokens); case .requests: return Double(p.requests); case .cost: return p.cost }
    }

    var body: some View {
        VStack(spacing: 14) {
            Picker("", selection: $m.range) {
                ForEach(ranges, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.segmented).labelsHidden()

            if let d = m.data {
                let t = d.totals
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    Card(title: "Вартість (за цінами API)", value: d.priced ? fmtCost(t.cost) : "—", sub: d.priced ? "" : "ціни недоступні")
                    Card(title: "Запитів", value: t.requests.formatted(), sub: "")
                    Card(title: "Оброблено токенів", value: fmtTokens(t.tokens), sub: "Вхід \(t.input.formatted()) · Вихід \(fmtTokens(t.output))")
                    Card(title: "Влучання в кеш", value: String(format: "%.1f%%", t.hitRate * 100),
                         sub: "Створено \(fmtTokens(t.cache_creation)) · Прочитано \(fmtTokens(t.cache_read))")
                }
                if let u = d.unpriced_tokens, u > 0, d.priced {
                    Text("⚠️ \(fmtTokens(u)) токенів моделей без ціни не враховано у вартості.")
                        .font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Динаміка").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $m.metric) {
                            ForEach(DashModel.Metric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 240)
                    }
                    Chart(Array(d.series.enumerated()), id: \.offset) { i, p in
                        BarMark(x: .value("t", i), y: .value(m.metric.rawValue, value(p)))
                            .foregroundStyle(Color.blue.gradient)
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 7)) { v in
                            AxisGridLine()
                            AxisValueLabel {
                                if let i = v.as(Int.self), i >= 0, i < d.series.count { Text(d.series[i].label) }
                            }
                        }
                    }
                    .chartYAxis {
                        AxisMarks { v in
                            AxisGridLine()
                            AxisValueLabel {
                                if let x = v.as(Double.self) {
                                    Text(m.metric == .tokens ? fmtTokens(Int(x)) : m.metric == .cost ? fmtCost(x) : Int(x).formatted())
                                }
                            }
                        }
                    }
                    .frame(height: 190)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.07)))

                if !d.models.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("За моделями").font(.callout).foregroundStyle(.secondary)
                        ForEach(d.models.prefix(5)) { r in
                            HStack {
                                Text(r.model).lineLimit(1)
                                Spacer()
                                Text("\(fmtTokens(r.tokens)) · \(r.requests.formatted()) запитів · \(fmtCost(r.cost))")
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }.font(.callout)
                        }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.07)))
                }
            } else if m.failed {
                Spacer(); Text("Не вдалося порахувати статистику").foregroundStyle(.secondary); Spacer()
            } else {
                Spacer(); ProgressView(); Spacer()
            }
            HStack {
                Text("Вартість — еквівалент цін API, а не реальні витрати за підписку. Акаунти зі спільною історією рахуються разом.")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                if m.loading && m.data != nil { ProgressView().controlSize(.small) }
                Button("Оновити") { m.load(force: true) }.controlSize(.small)
            }
        }
        .onAppear { m.load(force: true) }
    }
}
