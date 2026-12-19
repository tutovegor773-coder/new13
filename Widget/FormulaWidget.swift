import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Виджет «Формулы»: формулы физики с пояснениями и фактами, меняются сами.

enum FormulaWidgetCategory: String, AppEnum {
    case all, mech, heat, elec, magn, wave, optic, quant

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Раздел"
    static let caseDisplayRepresentations: [FormulaWidgetCategory: DisplayRepresentation] = [
        .all: "Все разделы", .mech: "Механика", .heat: "Тепловые явления", .elec: "Электричество",
        .magn: "Магнетизм", .wave: "Колебания и волны", .optic: "Оптика", .quant: "Атом, кванты, СТО",
    ]
    var cat: FCat? { FCat(rawValue: rawValue) }
}

enum FormulaWidgetInterval: String, AppEnum {
    case min30, hour1, hour3, day

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Как часто менять"
    static let caseDisplayRepresentations: [FormulaWidgetInterval: DisplayRepresentation] = [
        .min30: "Каждые 30 минут", .hour1: "Каждый час", .hour3: "Каждые 3 часа", .day: "Раз в день",
    ]
    var minutes: Int {
        switch self {
        case .min30: return 30
        case .hour1: return 60
        case .hour3: return 180
        case .day: return 1440
        }
    }
}

enum FormulaWidgetStyle: String, AppEnum {
    case app, plain, aurora, sunset, ocean, forest, candy, lavender, midnight, graphite, nebula, galaxy, redPlanet, earth

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Оформление"
    static let caseDisplayRepresentations: [FormulaWidgetStyle: DisplayRepresentation] = [
        .app: "Как в приложении", .plain: "Простое", .aurora: "Северное сияние", .sunset: "Закат",
        .ocean: "Океан", .forest: "Лес", .candy: "Леденец", .lavender: "Лаванда",
        .midnight: "Полночь", .graphite: "Графит", .nebula: "Туманность", .galaxy: "Галактика",
        .redPlanet: "Красная планета", .earth: "Земля из космоса",
    ]

    /// nil — взять оформление из приложения.
    var background: AppBackground? {
        switch self {
        case .app: return nil
        case .plain: return AppBackground.plain
        case .aurora: return AppBackground.aurora
        case .sunset: return AppBackground.sunset
        case .ocean: return AppBackground.ocean
        case .forest: return AppBackground.forest
        case .candy: return AppBackground.candy
        case .lavender: return AppBackground.lavender
        case .midnight: return AppBackground.midnight
        case .graphite: return AppBackground.graphite
        case .nebula: return AppBackground.nebula
        case .galaxy: return AppBackground.galaxy
        case .redPlanet: return AppBackground.redPlanet
        case .earth: return AppBackground.earth
        }
    }
}

struct FormulaWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Формулы"
    static var description = IntentDescription("Формулы физики с пояснениями и интересными фактами.")

    @Parameter(title: "Раздел", default: .all)
    var category: FormulaWidgetCategory

    @Parameter(title: "Менять", default: .hour1)
    var interval: FormulaWidgetInterval

    @Parameter(title: "Оформление", default: .app)
    var style: FormulaWidgetStyle

    init() {}
}

struct FormulaEntry: TimelineEntry {
    let date: Date
    let formula: Formula
    let background: AppBackground
}

struct FormulaProvider: AppIntentTimelineProvider {
    typealias Entry = FormulaEntry
    typealias Intent = FormulaWidgetIntent

    func placeholder(in context: Context) -> FormulaEntry {
        FormulaEntry(date: Date(), formula: FormulaBook.all[0], background: .plain)
    }

    func snapshot(for configuration: FormulaWidgetIntent, in context: Context) async -> FormulaEntry {
        make(Date(), configuration)
    }

    func timeline(for configuration: FormulaWidgetIntent, in context: Context) async -> Timeline<FormulaEntry> {
        let secs = TimeInterval(configuration.interval.minutes * 60)
        let now = Date()
        let slotStart = floor(now.timeIntervalSince1970 / secs) * secs
        var entries: [FormulaEntry] = [make(now, configuration)]
        for i in 1..<24 {
            entries.append(make(Date(timeIntervalSince1970: slotStart + Double(i) * secs), configuration))
        }
        return Timeline(entries: entries, policy: .atEnd)
    }

    private func make(_ date: Date, _ cfg: FormulaWidgetIntent) -> FormulaEntry {
        let secs = Double(cfg.interval.minutes * 60)
        let slot = Int(date.timeIntervalSince1970 / secs)
        let f = FormulaBook.forSlot(slot, cat: cfg.category.cat)
        let bg = cfg.style.background ?? Store.load().background
        return FormulaEntry(date: date, formula: f, background: bg)
    }
}

// MARK: Вид

private struct WidgetStars: View {
    var body: some View {
        GeometryReader { g in
            let pts = Self.points
            ZStack {
                ForEach(0..<pts.count, id: \.self) { i in
                    Circle()
                        .fill(Color.white.opacity(pts[i].a))
                        .frame(width: pts[i].r, height: pts[i].r)
                        .position(x: pts[i].x * g.size.width, y: pts[i].y * g.size.height)
                }
            }
        }
    }

    private struct P { let x: CGFloat; let y: CGFloat; let r: CGFloat; let a: Double }
    private static let points: [P] = {
        var g: UInt64 = 42
        func next() -> Double {
            g = g &* 6364136223846793005 &+ 1442695040888963407
            return Double((g >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
        }
        var out: [P] = []
        for _ in 0..<45 {
            out.append(P(x: CGFloat(next()), y: CGFloat(next()), r: CGFloat(1 + next() * 1.8), a: 0.35 + next() * 0.65))
        }
        return out
    }()
}

struct FormulaWidgetView: View {
    let entry: FormulaEntry
    @Environment(\.widgetFamily) private var family

    private var onGradient: Bool { entry.background != .plain }
    private var fg: Color { onGradient ? Color.white : Color.primary }
    private var fg2: Color { onGradient ? Color.white.opacity(0.78) : Color.secondary }

    var body: some View {
        let f = entry.formula
        content(f)
            .padding(2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) { background }
    }

    @ViewBuilder private var background: some View {
        if entry.background == .plain {
            Color(.secondarySystemBackground)
        } else {
            ZStack {
                LinearGradient(colors: entry.background.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                if entry.background.isSpace { WidgetStars() }
                Color.black.opacity(entry.background.isSpace ? 0.25 : 0.18)
            }
        }
    }

    @ViewBuilder private func content(_ f: Formula) -> some View {
        switch family {
        case .systemSmall:
            VStack(alignment: .leading, spacing: 4) {
                header(f)
                Spacer(minLength: 0)
                Text(f.expr)
                    .font(.system(size: 24, weight: .semibold, design: .serif))
                    .foregroundStyle(fg)
                    .lineLimit(2).minimumScaleFactor(0.45)
                Text(f.title).font(.caption2).foregroundStyle(fg2).lineLimit(2)
            }
        case .systemMedium:
            VStack(alignment: .leading, spacing: 6) {
                header(f)
                Text(f.expr)
                    .font(.system(size: 30, weight: .semibold, design: .serif))
                    .foregroundStyle(fg).lineLimit(1).minimumScaleFactor(0.45)
                Text(f.title).font(.caption.weight(.semibold)).foregroundStyle(fg).lineLimit(1)
                Text(f.about).font(.caption).foregroundStyle(fg2).lineLimit(3)
            }
        default:
            VStack(alignment: .leading, spacing: 8) {
                header(f)
                Text(f.expr)
                    .font(.system(size: 34, weight: .semibold, design: .serif))
                    .foregroundStyle(fg).lineLimit(1).minimumScaleFactor(0.45)
                Text(f.title).font(.subheadline.weight(.semibold)).foregroundStyle(fg).lineLimit(2)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(f.vars.prefix(5)) { v in
                        HStack(spacing: 6) {
                            Text(v.s).font(.system(size: 14, weight: .semibold, design: .serif)).foregroundStyle(fg)
                                .frame(width: 34, alignment: .leading)
                            Text("\(v.n), \(v.u)").font(.caption).foregroundStyle(fg2).lineLimit(1)
                        }
                    }
                }
                Text(f.about).font(.caption).foregroundStyle(fg).lineLimit(3)
                Spacer(minLength: 0)
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "lightbulb.fill").font(.caption).foregroundStyle(Color.yellow)
                    Text(f.fact).font(.caption2).foregroundStyle(fg2).lineLimit(3)
                }
            }
        }
    }

    private func header(_ f: Formula) -> some View {
        HStack(spacing: 4) {
            Image(systemName: f.cat.icon).font(.caption2)
            Text(f.cat.title).font(.caption2.weight(.semibold)).lineLimit(1)
        }
        .foregroundStyle(onGradient ? Color.white.opacity(0.9) : f.cat.color)
    }
}

struct FormulaWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "FormulaWidget", intent: FormulaWidgetIntent.self, provider: FormulaProvider()) { entry in
            FormulaWidgetView(entry: entry)
        }
        .configurationDisplayName("Формулы")
        .description("Формулы физики с пояснениями и фактами. Меняются сами: раздел, частоту и оформление можно выбрать.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct PlannerWidgetBundle: WidgetBundle {
    var body: some Widget {
        PlannerWidget()
        FormulaWidget()
    }
}
