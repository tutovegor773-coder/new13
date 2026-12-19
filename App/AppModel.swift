import SwiftUI
import WidgetKit
import UserNotifications
import PhotosUI

@main
struct SchoolPlannerApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInBackground = false

    init() {
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        Notifier.registerCategories()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(model.data.background.forcedColorScheme ?? model.data.theme.colorScheme)
                .tint(model.data.background.accent)
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background:
                        wasInBackground = true
                    case .active:
                        model.refreshAfterWake()
                        if wasInBackground {
                            wasInBackground = false
                            model.triggerGreeting()
                        }
                    default:
                        break
                    }
                }
        }
    }
}

/// Результат разбора расписания на один день — показывается пользователю на подтверждение.
struct DayDraft: Identifiable {
    let id = UUID()
    var lessons: [Lesson]
    var weekday: Int          // 1 = понедельник … 7 = воскресенье
    var date: Date
    var detected: Bool        // день недели / дата найдены в документе автоматически
}

enum DayScope: Int, CaseIterable, Identifiable {
    case everyWeek = 0        // повторять на всех неделях
    case singleDate = 1       // только на выбранную дату
    var id: Int { rawValue }
}

/// Группа уроков одного дня, найденная в документе. День недели можно поправить вручную.
struct WeekGroup: Identifiable {
    let id = UUID()
    var weekday: Int
    var lessons: [Lesson]
    var include = true
}

/// Результат разбора расписания на неделю — показывается на подтверждение.
struct WeekDraft: Identifiable {
    let id = UUID()
    var groups: [WeekGroup]
    var staged: URL
    var displayName: String
}

/// Найденное время звонков — показывается на подтверждение.
struct BellDraft: Identifiable {
    let id = UUID()
    var bells: [Bell]
    var displayName: String
}

struct ImportProgress: Equatable {
    var done: Int
    var total: Int
}

enum ImportKind {
    case permanent            // постоянное расписание (на неделю)
    case oneDay               // расписание одного дня
}

@MainActor
final class AppModel: ObservableObject {
    /// Нужны уведомлениям: ответ на вопрос о дне может прийти, когда окно приложения ещё не создано.
    static weak var current: AppModel?
    static var pendingMoodPrompt = false
    static var pendingMoodDate: Date?
    static var pendingReportKey: String?

    @Published var data: PlannerData { didSet { scheduleSave() } }
    @Published var importing = false
    @Published var importMessage: String?
    @Published var batchResult: String?
    @Published var importProgress: ImportProgress?
    @Published var dayDraft: DayDraft?
    @Published var weekDraft: WeekDraft?
    @Published var bellDraft: BellDraft?
    @Published var introPending: Bool
    @Published var greetingToken: UUID?
    @Published var showMood = false
    @Published var moodDate = Date()
    @Published var monthReport: MonthReport?
    private var saveTask: Task<Void, Never>?

    init() {
        var d = Store.load()
        if AppModel.migrateLegacy(&d) { Store.save(d) }
        // Одноразовое обновление внешнего вида: переводим существующие установки на новый фон Земли.
        // Пользователь сможет выбрать другое оформление позже в настройках.
        let appearanceMigrationKey = "schoolplanner.visualStyleMigration.20"
        if !UserDefaults.standard.bool(forKey: appearanceMigrationKey) {
            d.background = .earth
            UserDefaults.standard.set(true, forKey: appearanceMigrationKey)
            Store.save(d)
        }
        data = d
        introPending = d.showIntro
        AppModel.current = self

        let center = NotificationCenter.default
        center.addObserver(forName: .openMoodPrompt, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.presentPendingMood() }
        }
        center.addObserver(forName: .openMonthReport, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.presentPendingReport() }
        }
        let dayChange: [Notification.Name] = [.NSCalendarDayChanged, UIApplication.significantTimeChangeNotification]
        for name in dayChange {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.dayChanged() }
            }
        }
        if AppModel.pendingMoodPrompt { presentPendingMood() }
        if AppModel.pendingReportKey != nil { presentPendingReport() }
    }

    var engine: ScheduleEngine { ScheduleEngine(data: data) }

    /// Старые версии хранили одно расписание в `lessons` и один исходный файл — переносим в библиотеку.
    private static func migrateLegacy(_ d: inout PlannerData) -> Bool {
        guard d.schedules.isEmpty, !d.lessons.isEmpty else { return false }
        var set = ScheduleSet(name: d.sourceFileName ?? "Моё расписание", kind: .permanent, lessons: d.lessons)
        set.className = d.className
        if let src = Store.legacySourceURL, let ext = Store.saveSource(staged: src, id: set.id) {
            set.sourceExt = ext
        }
        d.schedules = [set]
        d.lessons = []
        return true
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            Store.save(self.data)
            Notifier.reschedule(self.data)
        }
    }

    // MARK: Ручная перестановка уроков

    /// Запоминает порядок уроков на конкретный день (исходные номера уроков в новом порядке).
    /// Номера и время звонков при этом подставляются движком расписания.
    func setLessonOrder(_ order: [Int], for date: Date, original: [Int]) {
        let key = DayKey.string(date)
        if order == original {
            data.dayOrders[key] = nil
        } else {
            data.dayOrders[key] = order
        }
        // Чистим старые записи, чтобы список не рос бесконечно.
        let limit = DayKey.string(Date().addingTimeInterval(-45 * 86_400))
        for k in data.dayOrders.keys where k < limit { data.dayOrders[k] = nil }
    }

    func resetLessonOrder(for date: Date) {
        data.dayOrders[DayKey.string(date)] = nil
    }

    // MARK: Вход в приложение, смена дня

    func setName(_ name: String) {
        data.userName = name
        triggerGreeting()
    }

    func triggerGreeting() {
        guard data.showGreeting, !data.userName.isEmpty else { return }
        greetingToken = UUID()
    }

    func finishIntro() {
        introPending = false
        triggerGreeting()
    }

    /// Вызывается при первом показе главного окна, если заставка выключена.
    func coldStart() {
        if !introPending { triggerGreeting() }
    }

    func refreshAfterWake() {
        Notifier.reschedule(data)
        WidgetCenter.shared.reloadAllTimelines()
        checkMonthlyReport()
    }

    /// Наступил новый день (полночь, смена часового пояса): обновляем экран, уведомления и виджет.
    private func dayChanged() {
        objectWillChange.send()
        Notifier.reschedule(data)
        WidgetCenter.shared.reloadAllTimelines()
        checkMonthlyReport()
    }

    // MARK: Настроение

    func recordMood(_ score: Int, on date: Date = Date()) {
        guard (1...10).contains(score) else { return }
        data.moods[DayKey.string(date)] = score
    }

    func presentMood(date: Date) {
        moodDate = date
        showMood = true
    }

    private func presentPendingMood() {
        moodDate = AppModel.pendingMoodDate ?? Date()
        AppModel.pendingMoodPrompt = false
        AppModel.pendingMoodDate = nil
        showMood = true
    }

    private func presentPendingReport() {
        guard let key = AppModel.pendingReportKey, let n = Int(key) else { return }
        AppModel.pendingReportKey = nil
        if let r = data.monthReport(year: n / 100, month: n % 100) { monthReport = r }
    }

    /// В новом месяце показываем итоги прошлого (один раз).
    func checkMonthlyReport() {
        guard data.monthlyReportEnabled else { return }
        let cal = Calendar.current
        guard let prev = cal.date(byAdding: .month, value: -1, to: Date()) else { return }
        let c = cal.dateComponents([.year, .month], from: prev)
        guard let y = c.year, let m = c.month else { return }
        let key = String(format: "%04d%02d", y, m)
        guard data.lastReportedMonth < key, let report = data.monthReport(year: y, month: m) else { return }
        data.lastReportedMonth = key
        monthReport = report
    }

    func clearMoods() {
        data.moods = [:]
    }

    // MARK: Класс

    func setClass(_ name: String) {
        let changed = name != data.className
        data.className = name
        guard changed else { return }
        let permanents = data.schedules.filter { $0.kind == .permanent && Store.sourceURL(for: $0) != nil }
        guard !permanents.isEmpty else { return }
        Task {
            importing = true
            defer { importing = false }
            for s in permanents {
                guard let src = Store.sourceURL(for: s) else { continue }
                do {
                    let found = try await ScheduleImporter.lessons(from: src, className: name)
                    if let i = data.schedules.firstIndex(where: { $0.id == s.id }) {
                        data.schedules[i].lessons = found
                        data.schedules[i].className = name
                    }
                } catch {
                    importMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: Постоянное расписание (на неделю)

    func importDocument(from url: URL) async {
        importing = true
        defer { importing = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let staged = try Store.stageSource(from: url)
            try await finishImport(staged, displayName: url.lastPathComponent)
        } catch {
            importMessage = error.localizedDescription
        }
    }

    func importPhoto(_ photo: Data) async {
        importing = true
        defer { importing = false }
        do {
            let staged = try Store.stageSource(data: photo, ext: "jpg")
            try await finishImport(staged, displayName: "Фото расписания")
        } catch {
            importMessage = error.localizedDescription
        }
    }

    private func finishImport(_ staged: URL, displayName: String) async throws {
        do {
            let found = try await ScheduleImporter.lessons(from: staged, className: data.className)
            // Группируем по дням недели в порядке появления — пользователь проверит и поправит день.
            var order: [Int] = []
            for l in found where !order.contains(l.weekday) { order.append(l.weekday) }
            let groups = order.map { wd in
                WeekGroup(weekday: wd, lessons: found.filter { $0.weekday == wd }.sorted { $0.number < $1.number })
            }
            weekDraft = WeekDraft(groups: groups, staged: staged, displayName: displayName)
        } catch {
            Store.discardStaged(staged)
            throw error
        }
    }

    /// Добавляет проверенное расписание недели в библиотеку. Старые расписания остаются.
    func applyWeek(_ draft: WeekDraft) {
        var all: [Lesson] = []
        for g in draft.groups where g.include {
            for var l in g.lessons {
                l.weekday = g.weekday
                l.week = .both
                all.append(l)
            }
        }
        guard !all.isEmpty else {
            Store.discardStaged(draft.staged)
            return
        }
        var set = ScheduleSet(name: draft.displayName, kind: .permanent, lessons: all)
        set.className = data.className
        set.sourceExt = Store.saveSource(staged: draft.staged, id: set.id)
        data.schedules.append(set)
    }

    func cancelWeek(_ draft: WeekDraft) {
        Store.discardStaged(draft.staged)
    }

    // MARK: Расписание на один день

    func importDay(from url: URL) async {
        importing = true
        defer { importing = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let staged = try Store.stageSource(from: url)
            try await finishDayImport(staged, displayName: url.lastPathComponent)
        } catch {
            importMessage = error.localizedDescription
        }
    }

    func importDayPhoto(_ photo: Data) async {
        importing = true
        defer { importing = false }
        do {
            let staged = try Store.stageSource(data: photo, ext: "jpg")
            try await finishDayImport(staged, displayName: "")
        } catch {
            importMessage = error.localizedDescription
        }
    }

    private func finishDayImport(_ staged: URL, displayName: String) async throws {
        defer { Store.discardStaged(staged) }
        let parsed = try await ScheduleImporter.dayLessons(from: staged, displayName: displayName)
        let e = engine
        let date = parsed.date ?? nextDate(forWeekday: parsed.weekday ?? e.weekday(of: Date()))
        let weekday = parsed.weekday ?? e.weekday(of: date)
        dayDraft = DayDraft(lessons: parsed.lessons, weekday: weekday, date: date,
                            detected: parsed.weekday != nil || parsed.date != nil)
    }

    /// Ближайшая (включая сегодня) дата с нужным днём недели.
    func nextDate(forWeekday wd: Int, from ref: Date = Date()) -> Date {
        let e = engine
        let start = e.cal.startOfDay(for: ref)
        for i in 0..<7 {
            if let d = e.cal.date(byAdding: .day, value: i, to: start), e.weekday(of: d) == wd { return d }
        }
        return start
    }

    private static let dayNames = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"]

    /// Сохраняет расписание дня в библиотеку: на каждую неделю или только на одну дату.
    func applyDay(_ draft: DayDraft, scope: DayScope) {
        var items: [Lesson] = []
        for l in draft.lessons {
            var x = l
            x.subject = x.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            if !x.subject.isEmpty { items.append(x) }
        }
        guard !items.isEmpty else { return }
        switch scope {
        case .everyWeek:
            var lessons: [Lesson] = []
            for var l in items {
                l.weekday = draft.weekday
                l.week = .both
                lessons.append(l)
            }
            let idx = max(0, min(6, draft.weekday - 1))
            var set = ScheduleSet(name: "День: " + AppModel.dayNames[idx], kind: .permanent, lessons: lessons)
            set.className = data.className
            data.schedules.append(set)
        case .singleDate:
            let f = DateFormatter()
            f.locale = Locale(identifier: "ru_RU")
            f.dateFormat = "d MMMM"
            addDaySet(lessons: items, date: draft.date, name: "Расписание на " + f.string(from: draft.date))
        }
    }

    /// Добавляет расписание на дату. Расписания той же даты не затираются: действует самое новое.
    private func addDaySet(lessons: [Lesson], date: Date, name: String) {
        let day = engine.cal.startOfDay(for: date)
        let wd = engine.weekday(of: day)
        var items: [Lesson] = []
        for l in lessons {
            var x = l
            x.subject = x.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            x.weekday = wd
            if !x.subject.isEmpty { items.append(x) }
        }
        guard !items.isEmpty else { return }
        let set = ScheduleSet(name: name.isEmpty ? "Расписание дня" : name, kind: .oneDay, date: day, lessons: items)
        data.daySchedules[DayKey.string(day), default: []].append(set)
    }

    // MARK: Загрузка многих файлов и фото сразу

    func importFiles(_ urls: [URL], kind: ImportKind) async {
        guard !urls.isEmpty else { return }
        if urls.count == 1 {
            if kind == .permanent { await importDocument(from: urls[0]) } else { await importDay(from: urls[0]) }
            return
        }
        importing = true
        importProgress = ImportProgress(done: 0, total: urls.count)
        defer {
            importing = false
            importProgress = nil
        }
        var used = Set<String>()
        var added = 0
        var failed = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let staged = try Store.stageSource(from: url)
                try await ingest(staged: staged, displayName: url.lastPathComponent, kind: kind, used: &used)
                added += 1
            } catch {
                failed += 1
            }
            importProgress = ImportProgress(done: added + failed, total: urls.count)
        }
        batchResult = summary(added: added, failed: failed)
    }

    func importPhotoItems(_ items: [PhotosPickerItem], kind: ImportKind) async {
        guard !items.isEmpty else { return }
        if items.count == 1 {
            if let d = try? await items[0].loadTransferable(type: Data.self) {
                if kind == .permanent { await importPhoto(d) } else { await importDayPhoto(d) }
            }
            return
        }
        importing = true
        importProgress = ImportProgress(done: 0, total: items.count)
        defer {
            importing = false
            importProgress = nil
        }
        var used = Set<String>()
        var added = 0
        var failed = 0
        for (i, item) in items.enumerated() {
            do {
                guard let photo = try await item.loadTransferable(type: Data.self) else { throw ImportError.unreadable }
                let staged = try Store.stageSource(data: photo, ext: "jpg")
                try await ingest(staged: staged, displayName: "Фото \(i + 1)", kind: kind, used: &used)
                added += 1
            } catch {
                failed += 1
            }
            importProgress = ImportProgress(done: added + failed, total: items.count)
        }
        batchResult = summary(added: added, failed: failed)
    }

    private func summary(added: Int, failed: Int) -> String {
        if failed == 0 { return "Добавлено расписаний: \(added). Все они сохранены в библиотеке и не заменяют друг друга." }
        return "Добавлено расписаний: \(added). Не удалось распознать: \(failed). Их можно загрузить по одному и поправить вручную."
    }

    /// Разбирает один файл без вопросов к пользователю (для пакетной загрузки).
    private func ingest(staged: URL, displayName: String, kind: ImportKind, used: inout Set<String>) async throws {
        switch kind {
        case .permanent:
            do {
                let found = try await ScheduleImporter.lessons(from: staged, className: data.className)
                let sorted = found.sorted { ($0.weekday, $0.number) < ($1.weekday, $1.number) }
                var set = ScheduleSet(name: displayName, kind: .permanent, lessons: sorted)
                set.className = data.className
                set.sourceExt = Store.saveSource(staged: staged, id: set.id)
                data.schedules.append(set)
            } catch {
                Store.discardStaged(staged)
                throw error
            }
        case .oneDay:
            defer { Store.discardStaged(staged) }
            let parsed = try await ScheduleImporter.dayLessons(from: staged, displayName: displayName)
            let date = pickDate(parsed, used: &used)
            addDaySet(lessons: parsed.lessons, date: date, name: displayName)
        }
    }

    /// Дата для файла без вопросов: из документа; иначе по дню недели; иначе первый свободный день с сегодняшнего.
    private func pickDate(_ parsed: DayParse, used: inout Set<String>) -> Date {
        let cal = engine.cal
        var date = cal.startOfDay(for: Date())
        if let d = parsed.date {
            date = cal.startOfDay(for: d)
        } else if let wd = parsed.weekday {
            date = nextDate(forWeekday: wd)
            while used.contains(DayKey.string(date)) {
                date = cal.date(byAdding: .day, value: 7, to: date) ?? date.addingTimeInterval(7 * 86_400)
            }
        } else {
            while used.contains(DayKey.string(date)) {
                date = cal.date(byAdding: .day, value: 1, to: date) ?? date.addingTimeInterval(86_400)
            }
        }
        used.insert(DayKey.string(date))
        return date
    }

    // MARK: Библиотека расписаний

    func setEnabled(_ set: ScheduleSet, _ on: Bool) {
        var d = data
        switch set.kind {
        case .permanent:
            if let i = d.schedules.firstIndex(where: { $0.id == set.id }) { d.schedules[i].enabled = on }
        case .oneDay:
            guard let date = set.date else { return }
            let k = DayKey.string(date)
            if let i = d.daySchedules[k]?.firstIndex(where: { $0.id == set.id }) { d.daySchedules[k]?[i].enabled = on }
        }
        data = d
    }

    func deleteSet(_ set: ScheduleSet) {
        var d = data
        switch set.kind {
        case .permanent:
            Store.removeSource(for: set)
            d.schedules.removeAll { $0.id == set.id }
        case .oneDay:
            guard let date = set.date else { return }
            let k = DayKey.string(date)
            d.daySchedules[k]?.removeAll { $0.id == set.id }
            if d.daySchedules[k]?.isEmpty == true { d.daySchedules[k] = nil }
        }
        data = d
    }

    /// Делает постоянное расписание самым приоритетным (оно перекрывает остальные в общих днях).
    func promote(_ set: ScheduleSet) {
        var d = data
        guard let i = d.schedules.firstIndex(where: { $0.id == set.id }) else { return }
        let s = d.schedules.remove(at: i)
        d.schedules.append(s)
        data = d
    }

    func deletePastDays() {
        let todayKey = DayKey.string(Date())
        var d = data
        d.daySchedules = d.daySchedules.filter { $0.key >= todayKey }
        data = d
    }

    func deleteAllSchedules() {
        for s in data.schedules { Store.removeSource(for: s) }
        var d = data
        d.schedules = []
        d.daySchedules = [:]
        data = d
    }

    // MARK: Звонки по файлу или фото

    func importBells(from url: URL) async {
        importing = true
        defer { importing = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let staged = try Store.stageSource(from: url)
            defer { Store.discardStaged(staged) }
            let bells = try await ScheduleImporter.bells(from: staged)
            bellDraft = BellDraft(bells: bells, displayName: url.lastPathComponent)
        } catch {
            importMessage = error.localizedDescription
        }
    }

    func importBellsPhoto(_ photo: Data) async {
        importing = true
        defer { importing = false }
        do {
            let staged = try Store.stageSource(data: photo, ext: "jpg")
            defer { Store.discardStaged(staged) }
            let bells = try await ScheduleImporter.bells(from: staged)
            bellDraft = BellDraft(bells: bells, displayName: "Фото звонков")
        } catch {
            importMessage = error.localizedDescription
        }
    }

    func applyBells(_ draft: BellDraft) {
        data.bells = draft.bells
    }

    // MARK: Заметки

    /// Предметы из расписаний (для выбора в заметке).
    var subjects: [String] {
        var all = Set(data.lessons.map { $0.subject })
        for s in data.schedules { for l in s.lessons { all.insert(l.subject) } }
        for arr in data.daySchedules.values { for s in arr { for l in s.lessons { all.insert(l.subject) } } }
        return all.filter { !$0.isEmpty }.sorted()
    }

    func saveNote(_ n: Note) {
        var d = data
        if let i = d.notes.firstIndex(where: { $0.id == n.id }) {
            d.notes[i] = n
        } else {
            d.notes.insert(n, at: 0)
        }
        data = d
    }

    func deleteNote(_ n: Note) {
        for a in n.attachments { Store.removeAttachment(a) }
        data.notes.removeAll { $0.id == n.id }
    }

    func toggleDone(_ n: Note) {
        guard let i = data.notes.firstIndex(where: { $0.id == n.id }) else { return }
        data.notes[i].done.toggle()
    }

    /// Незавершённые заметки, относящиеся к этому дню: с датой на этот день или привязанные к предмету, который сегодня есть.
    func notes(on day: Date, lessons: [ResolvedLesson]) -> [Note] {
        let cal = engine.cal
        let subjects = Set(lessons.map { $0.subject.lowercased() })
        return data.notes.filter { n in
            guard !n.done else { return false }
            if let d = n.date { return cal.isDate(d, inSameDayAs: day) }
            return !n.subject.isEmpty && subjects.contains(n.subject.lowercased())
        }
    }

    func openNotesCount(subject: String) -> Int {
        data.notes.filter { !$0.done && $0.subject.lowercased() == subject.lowercased() }.count
    }

    func restore(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url),
              let v = try? JSONDecoder().decode(PlannerData.self, from: d) else {
            importMessage = "Не удалось прочитать файл резервной копии."
            return
        }
        data = v
    }
}

// MARK: - Уведомления: «скоро урок», «Как прошел ваш день?», месячный отчёт

enum Notifier {
    static let moodCategory = "MOOD_RATING"
    static let reportCategory = "MONTH_REPORT"
    static let moodTextAction = "MOOD_TEXT"
    static let moodOpenAction = "MOOD_OPEN"

    /// Кнопки под вопросом о дне: ввод оценки прямо в уведомлении и открытие приложения.
    static func registerCategories() {
        let rate = UNTextInputNotificationAction(identifier: moodTextAction,
                                                 title: "Оценить (1–10)",
                                                 options: [],
                                                 textInputButtonTitle: "Отправить",
                                                 textInputPlaceholder: "Число от 1 до 10")
        let open = UNNotificationAction(identifier: moodOpenAction, title: "Выбрать оценку", options: [.foreground])
        let mood = UNNotificationCategory(identifier: moodCategory, actions: [rate, open],
                                          intentIdentifiers: [], options: [])
        let report = UNNotificationCategory(identifier: reportCategory, actions: [],
                                            intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([mood, report])
    }

    static func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// iOS хранит не более 64 запланированных уведомлений: вопросы о дне и отчёт получают место первыми,
    /// остальное отдаётся ближайшим урокам.
    static func reschedule(_ data: PlannerData) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        StudyReminders.apply(center: center)

        let engine = ScheduleEngine(data: data)
        let cal = engine.cal
        let now = Date()
        let today = cal.startOfDay(for: now)
        var budget = 59 // 64 минус три ежедневных напоминания о занятиях

        if data.moodEnabled {
            for offset in 0..<10 {
                guard let day = cal.date(byAdding: .day, value: offset, to: today),
                      let fire = cal.date(byAdding: .minute, value: data.moodMinutes, to: day),
                      fire > now,
                      data.moods[DayKey.string(day)] == nil else { continue }
                let content = UNMutableNotificationContent()
                content.title = "Как прошел ваш день?"
                content.body = "Оцените день от 1 до 10"
                content.sound = .default
                NotificationIcon.attach(to: content)
                content.categoryIdentifier = moodCategory
                let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                center.add(UNNotificationRequest(identifier: "mood-" + DayKey.string(day), content: content, trigger: trigger))
                budget -= 1
            }
            if data.monthlyReportEnabled, scheduleMonthlyReport(data, cal: cal, now: now, center: center) {
                budget -= 1
            }
        }

        guard data.notificationsEnabled, data.hasAnySchedule, budget > 0 else { return }
        var count = 0
        for offset in 0..<21 {
            guard let day = cal.date(byAdding: .day, value: offset, to: today) else { continue }
            let all = engine.lessons(on: day)
            let list = data.notifyFirstOnly ? Array(all.prefix(1)) : all
            for l in list {
                let fire = l.start.addingTimeInterval(-Double(data.notifyMinutes) * 60)
                if fire <= now { continue }
                let content = UNMutableNotificationContent()
                content.title = "\(l.number) урок: " + titled(l.subject, emoji: data.showEmoji)
                let parts = [l.room.isEmpty ? "" : "каб. \(l.room)", l.teacher].filter { !$0.isEmpty }
                content.body = "Начало в \(l.start.hm)" + (parts.isEmpty ? "" : " · " + parts.joined(separator: " · "))
                content.sound = .default
                NotificationIcon.attach(to: content)
                let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                center.add(UNNotificationRequest(identifier: "lesson-\(Int(l.start.timeIntervalSince1970))",
                                                 content: content, trigger: trigger))
                count += 1
                if count >= budget { return }
            }
        }
    }

    /// Отчёт приходит в последний день месяца вечером. Среднее считается по оценкам на момент планирования
    /// (планирование повторяется при каждой новой оценке и при каждом открытии приложения).
    private static func scheduleMonthlyReport(_ data: PlannerData, cal: Calendar, now: Date,
                                              center: UNUserNotificationCenter) -> Bool {
        for monthOffset in 0..<2 {
            guard let ref = cal.date(byAdding: .month, value: monthOffset, to: now),
                  let range = cal.range(of: .day, in: .month, for: ref) else { continue }
            var c = cal.dateComponents([.year, .month], from: ref)
            c.day = range.count
            guard let lastDay = cal.date(from: c) else { continue }
            let minutes = min(data.moodMinutes + 45, 23 * 60 + 55)
            guard let fire = cal.date(byAdding: .minute, value: minutes, to: lastDay), fire > now else { continue }
            guard let y = c.year, let m = c.month, let report = data.monthReport(year: y, month: m) else { return false }
            let content = UNMutableNotificationContent()
            content.title = "Итоги месяца: настроение"
            content.body = report.summary
            content.sound = .default
            NotificationIcon.attach(to: content)
            content.categoryIdentifier = reportCategory
            content.userInfo = ["month": report.id]
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: "report-" + report.id, content: content, trigger: trigger))
            return true
        }
        return false
    }
}
