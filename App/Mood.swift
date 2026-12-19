import SwiftUI
import UIKit
import UserNotifications

extension Notification.Name {
    static let openMoodPrompt = Notification.Name("openMoodPrompt")
    static let openMonthReport = Notification.Name("openMonthReport")
}

// MARK: - Отчёт за месяц

struct MonthReport: Identifiable, Hashable {
    var year: Int
    var month: Int
    var average: Double
    var days: Int
    var best: Int
    var worst: Int

    var id: String { String(format: "%04d%02d", year, month) }

    var title: String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        guard let d = c.date(from: DateComponents(year: year, month: month, day: 1)) else { return id }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "LLLL yyyy"
        return f.string(from: d).capitalizedFirst
    }

    var averageText: String {
        String(format: "%.1f", average).replacingOccurrences(of: ".", with: ",")
    }

    var summary: String {
        "Среднее настроение за \(title): \(averageText) из 10 (оценено дней: \(days)). Лучший день: \(best), худший: \(worst)."
    }
}

extension PlannerData {
    func monthReport(year: Int, month: Int) -> MonthReport? {
        let prefix = String(format: "%04d%02d", year, month)
        let values = moods.filter { $0.key.hasPrefix(prefix) }.map { $0.value }
        guard !values.isEmpty else { return nil }
        let avg = Double(values.reduce(0, +)) / Double(values.count)
        return MonthReport(year: year, month: month, average: avg, days: values.count,
                           best: values.max() ?? 0, worst: values.min() ?? 0)
    }

    /// Все месяцы, в которых есть оценки: новые сверху.
    var moodReports: [MonthReport] {
        var keys = Set<String>()
        for k in moods.keys where k.count == 8 { keys.insert(String(k.prefix(6))) }
        var result: [MonthReport] = []
        for k in keys.sorted(by: >) {
            if let n = Int(k), let r = monthReport(year: n / 100, month: n % 100) { result.append(r) }
        }
        return result
    }
}

private struct MoodDay: Identifiable {
    let key: String
    let value: Int
    var id: String { key }
}

func moodColor(_ n: Int) -> Color {
    let t = Double(max(1, min(10, n)) - 1) / 9.0
    return Color(hue: t * 0.33, saturation: 0.62, brightness: 0.92)
}

// MARK: - Запись оценки (из приложения и из уведомления)

@MainActor
enum MoodRecorder {
    /// Если приложение запущено — пишем через модель, иначе (ответ из уведомления) прямо в хранилище.
    static func record(_ score: Int, on date: Date) {
        guard (1...10).contains(score) else { return }
        if let m = AppModel.current {
            m.recordMood(score, on: date)
        } else {
            var d = Store.load()
            d.moods[DayKey.string(date)] = score
            Store.save(d)
            Notifier.reschedule(d)
        }
    }

    static func requestPrompt(date: Date) {
        AppModel.pendingMoodPrompt = true
        AppModel.pendingMoodDate = date
        NotificationCenter.default.post(name: .openMoodPrompt, object: nil)
    }

    static func requestReport(key: String) {
        AppModel.pendingReportKey = key
        NotificationCenter.default.post(name: .openMonthReport, object: nil)
    }
}

// MARK: - Обработка нажатий на уведомления

final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        let date = response.notification.date
        if content.categoryIdentifier == Notifier.moodCategory {
            if let text = response as? UNTextInputNotificationResponse {
                let t = text.userText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let n = Int(t), (1...10).contains(n) {
                    await MainActor.run { MoodRecorder.record(n, on: date) }
                    return
                }
            }
            await MainActor.run { MoodRecorder.requestPrompt(date: date) }
        } else if content.categoryIdentifier == Notifier.reportCategory {
            let key = (content.userInfo["month"] as? String) ?? String(DayKey.string(date).prefix(6))
            await MainActor.run { MoodRecorder.requestReport(key: key) }
        }
    }
}

// MARK: - Окно «Как прошел ваш день?»

struct MoodPromptSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let date: Date
    @State private var picked: Int?

    private var dateText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM, EEEE"
        return f.string(from: date)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text("Как прошел ваш день?")
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                Text(dateText).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
                    ForEach(1...10, id: \.self) { n in
                        Button { choose(n) } label: {
                            Text("\(n)")
                                .font(.title2.bold())
                                .foregroundStyle(Color.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 58)
                                .background(moodColor(n), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(Color.primary, lineWidth: picked == n ? 3 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack {
                    Text("1 — очень плохо")
                    Spacer()
                    Text("10 — отлично")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(20)
            .navigationTitle("Настроение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
            }
            .onAppear { picked = model.data.moods[DayKey.string(date)] }
        }
    }

    private func choose(_ n: Int) {
        picked = n
        model.recordMood(n, on: date)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { dismiss() }
    }
}

// MARK: - Карточка на экране «Сегодня»

struct MoodCard: View {
    @EnvironmentObject var model: AppModel
    let now: Date

    private var rated: Bool { model.data.moods[DayKey.string(now)] != nil }
    private var evening: Bool { Calendar.current.component(.hour, from: now) >= 17 }

    var body: some View {
        if model.data.moodEnabled && evening && !rated {
            HStack(spacing: 12) {
                Image(systemName: "face.smiling").font(.title2).foregroundStyle(Lavender.deep)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Как прошел ваш день?").font(.headline)
                    Text("Оцените от 1 до 10").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Оценить") { model.presentMood(date: now) }
                    .buttonStyle(.borderedProminent)
            }
            .glassCard()
        }
    }
}

// MARK: - История настроения и отчёты по месяцам

struct MoodView: View {
    @EnvironmentObject var model: AppModel

    private func days(in r: MonthReport) -> [MoodDay] {
        model.data.moods
            .filter { $0.key.hasPrefix(r.id) }
            .map { MoodDay(key: $0.key, value: $0.value) }
            .sorted { $0.key > $1.key }
    }

    private func dayText(_ key: String) -> String {
        guard let d = DayKey.date(key) else { return key }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM, EEE"
        return f.string(from: d)
    }

    var body: some View {
        List {
            Section {
                Button { model.presentMood(date: Date()) } label: {
                    Label("Оценить сегодняшний день", systemImage: "face.smiling")
                }
            } footer: {
                Text("Вопрос приходит уведомлением в конце дня. Оценку можно написать прямо в уведомлении (число от 1 до 10) или выбрать в приложении. В последний день месяца придёт отчёт со средним настроением.")
            }

            if model.data.moodReports.isEmpty {
                Section {
                    Text("Оценок пока нет").foregroundStyle(.secondary)
                }
            }

            ForEach(model.data.moodReports) { r in
                Section {
                    ForEach(days(in: r)) { d in
                        HStack {
                            Text(dayText(d.key))
                            Spacer()
                            Text("\(d.value)")
                                .font(.headline)
                                .foregroundStyle(Color.white)
                                .frame(width: 38, height: 28)
                                .background(moodColor(d.value), in: Capsule())
                        }
                    }
                    .onDelete { idx in
                        let list = days(in: r)
                        for i in idx { model.data.moods[list[i].key] = nil }
                    }
                } header: {
                    HStack {
                        Text(r.title)
                        Spacer()
                        Text("среднее \(r.averageText)").foregroundStyle(.secondary)
                    }
                } footer: {
                    ShareLink(item: r.summary) { Label("Поделиться отчётом", systemImage: "square.and.arrow.up") }
                        .font(.footnote)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(BackgroundView())
        .navigationTitle("Настроение")
    }
}

// MARK: - Отчёт за месяц (окно)

struct MonthReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let report: MonthReport

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text("Итоги месяца").font(.title2.bold())
                Text(report.title).foregroundStyle(.secondary)
                Text(report.averageText)
                    .font(.system(size: 78, weight: .heavy, design: .rounded))
                    .foregroundStyle(moodColor(Int(report.average.rounded())))
                Text("среднее настроение из 10").foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    stat("Оценено дней", "\(report.days)")
                    stat("Лучший день", "\(report.best)")
                    stat("Худший день", "\(report.worst)")
                }
                ShareLink(item: report.summary) {
                    Label("Поделиться", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                Spacer()
            }
            .padding(24)
            .background(BackgroundView())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title2.bold())
            Text(title).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .glassCard()
    }
}
