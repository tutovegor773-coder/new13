import SwiftUI
import UserNotifications

// MARK: - Раздел «Учёба»
// Предметы → класс → тема → тренировка (блиц-опрос). Вопросы лежат в файлах physics_7.json … physics_11.json
// (их создают скрипты из папки Tools), поэтому новый предмет добавляется без правки кода экранов.
// Прогресс хранится в UserDefaults отдельно от расписания и не влияет на остальные данные приложения.

// MARK: Данные курсов

struct PracticeQuestion: Codable, Identifiable, Hashable {
    let id: String
    let q: String
    let options: [String]
    let answer: Int
    let explain: String
}

struct StudyNote: Codable, Hashable {
    let title: String
    let body: String
}

struct StudyExample: Codable, Hashable {
    let title: String
    let task: String
    let steps: [String]
    let answer: String
}

struct StudyArticleSection: Codable, Hashable, Identifiable {
    let id: String
    let heading: String
    let paragraphs: [String]?
    let bullets: [String]?
}

struct LetterExercise: Codable, Hashable, Identifiable {
    let id: String
    let pattern: String
    let answer: String
    let explain: String
}

struct RussianWord: Codable, Hashable, Identifiable {
    let id: String
    let word: String
    let category: String
    let note: String?
    let source: String?
}

struct RussianVocabularyData: Codable {
    let spelling: [RussianWord]
    let stress: [RussianWord]
}

struct StudyStory: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let era: String
    let text: String
}

struct PracticeTopic: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
    let summary: String
    let questions: [PracticeQuestion]
    let notes: [StudyNote]?
    let examples: [StudyExample]?
    let article: [StudyArticleSection]?
    let spellingExercises: [LetterExercise]?
}

struct PracticeCourse: Codable {
    let subject: String
    let grade: Int
    let topics: [PracticeTopic]

    var allQuestions: [PracticeQuestion] { topics.flatMap { $0.questions } }
}

enum StudySubject: String, CaseIterable, Identifiable {
    case physics, russian, math, english, history, social

    var id: String { rawValue }

    var title: String {
        switch self {
        case .physics: return "Физика"
        case .russian: return "Русский язык"
        case .math: return "Математика"
        case .english: return "Английский"
        case .history: return "История"
        case .social: return "Обществознание"
        }
    }

    var icon: String {
        switch self {
        case .physics: return "atom"
        case .russian: return "textformat"
        case .math: return "function"
        case .english: return "globe"
        case .history: return "building.columns"
        case .social: return "person.3"
        }
    }

    var color: Color {
        switch self {
        case .physics: return Color.blue
        case .russian: return Color.red
        case .math: return Color.orange
        case .english: return Color.green
        case .history: return Color.brown
        case .social: return Color.indigo
        }
    }

    var grades: [Int] { self == .history ? Array(5...11) : Array(7...11) }

    var gradesText: String { "\(grades.first ?? 7)–\(grades.last ?? 11) классы" }

    /// Предметы, для которых уже есть вопросы.
    var isReady: Bool { self == .physics || self == .russian || self == .history || self == .math || self == .social }
}

enum StudyLibrary {
    /// Декодированные курсы хранятся в памяти: повторное открытие тем не читает JSON с диска.
    private final class CourseCacheEntry: NSObject {
        let course: PracticeCourse
        init(_ course: PracticeCourse) { self.course = course }
    }

    private static let courseCache = NSCache<NSString, CourseCacheEntry>()
    private struct StoryBox: Codable { let stories: [StudyStory] }

    static func course(_ subject: StudySubject, grade: Int) -> PracticeCourse? {
        let key = "\(subject.rawValue)_\(grade)"
        let cacheKey = key as NSString
        if let cached = courseCache.object(forKey: cacheKey) { return cached.course }
        guard let url = Bundle.main.url(forResource: key, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PracticeCourse.self, from: data) else { return nil }
        courseCache.setObject(CourseCacheEntry(decoded), forKey: cacheKey)
        return decoded
    }

    private static let cachedVocabulary: RussianVocabularyData? = {
        guard let url = Bundle.main.url(forResource: "russian_vocabulary", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RussianVocabularyData.self, from: data)
    }()

    private static let cachedStories: [StudyStory] = {
        guard let url = Bundle.main.url(forResource: "history_stories", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let box = try? JSONDecoder().decode(StoryBox.self, from: data) else { return [] }
        return box.stories
    }()

    /// Исторические рассказы (файл history_stories.json).
    static func vocabulary() -> RussianVocabularyData? { cachedVocabulary }
    static func stories() -> [StudyStory] { cachedStories }

    /// Все вопросы всех готовых предметов. Формируется один раз за запуск приложения.
    private static let cachedAllQuestions: [PracticeQuestion] = {
        var all: [PracticeQuestion] = []
        for subject in StudySubject.allCases where subject.isReady {
            for grade in subject.grades {
                if let course = course(subject, grade: grade) { all.append(contentsOf: course.allQuestions) }
            }
        }
        return all
    }()

    static func allQuestions() -> [PracticeQuestion] { cachedAllQuestions }
}

// MARK: Иконка в уведомлениях

enum NotificationIcon {
    /// Добавляет к уведомлению картинку с иконкой приложения (notif_icon.png).
    static func attach(to content: UNMutableNotificationContent) {
        guard let src = Bundle.main.url(forResource: "notif_icon", withExtension: "png") else { return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ni-\(UUID().uuidString).png")
        do {
            try FileManager.default.copyItem(at: src, to: tmp)
            let attachment = try UNNotificationAttachment(identifier: "app-icon", url: tmp, options: nil)
            content.attachments = [attachment]
        } catch {
            // Без иконки уведомление всё равно придёт.
        }
    }
}

// MARK: Прогресс

final class StudyStore: ObservableObject {
    static let shared = StudyStore()

    /// 1 — на последний ответ дан верный, 0 — неверный.
    @Published private(set) var results: [String: Int]
    @Published private(set) var todayCount: Int
    private var todayDay: String
    private var lastDay: String
    private var streakValue: Int

    private init() {
        let d = UserDefaults.standard
        results = (d.dictionary(forKey: "study.results") as? [String: Int]) ?? [:]
        todayCount = d.integer(forKey: "study.todayCount")
        todayDay = d.string(forKey: "study.todayDay") ?? ""
        lastDay = d.string(forKey: "study.lastDay") ?? ""
        streakValue = d.integer(forKey: "study.streak")
    }

    private static func yesterdayKey() -> String {
        DayKey.string(Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())
    }

    /// Сколько дней подряд человек занимается (если вчера не занимался — серия прервана).
    var streak: Int {
        let today = DayKey.string(Date())
        return (lastDay == today || lastDay == Self.yesterdayKey()) ? streakValue : 0
    }

    var answeredToday: Int { todayDay == DayKey.string(Date()) ? todayCount : 0 }

    var totalCorrect: Int { results.values.filter { $0 == 1 }.count }
    var wrongCount: Int { results.values.filter { $0 == 0 }.count }

    func solved(in list: [PracticeQuestion]) -> Int { list.filter { results[$0.id] == 1 }.count }

    func wrong(in list: [PracticeQuestion]) -> [PracticeQuestion] { list.filter { results[$0.id] == 0 } }

    func record(_ id: String, correct: Bool) {
        let d = UserDefaults.standard
        let today = DayKey.string(Date())
        if todayDay != today {
            streakValue = (lastDay == Self.yesterdayKey()) ? streakValue + 1 : 1
            lastDay = today
            todayDay = today
            todayCount = 0
        }
        todayCount += 1
        results[id] = correct ? 1 : 0
        d.set(results, forKey: "study.results")
        d.set(todayCount, forKey: "study.todayCount")
        d.set(todayDay, forKey: "study.todayDay")
        d.set(lastDay, forKey: "study.lastDay")
        d.set(streakValue, forKey: "study.streak")
    }

    func resetAll() {
        let d = UserDefaults.standard
        for key in ["study.results", "study.todayCount", "study.todayDay", "study.lastDay", "study.streak"] {
            d.removeObject(forKey: key)
        }
        results = [:]
        todayCount = 0
        todayDay = ""
        lastDay = ""
        streakValue = 0
    }
}

// MARK: Напоминания (3 раза в день)

enum StudyReminders {
    private static let enabledKey = "study.reminders.enabled"
    private static let minutesKey = "study.reminders.minutes"
    private static let defaultMinutes = [8 * 60 + 30, 15 * 60 + 30, 19 * 60 + 30]

    private static let texts: [(String, String)] = [
        ("Утренняя разминка", "Пять вопросов по любому предмету, и день начнётся бодро."),
        ("Время потренироваться", "Блиц на пять минут: проверь, что помнишь."),
        ("Вечернее повторение", "Закрепи пройденное: реши пару заданий перед сном.")
    ]

    static var enabled: Bool {
        (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true
    }

    static var minutes: [Int] {
        let saved = (UserDefaults.standard.array(forKey: minutesKey) as? [Int]) ?? defaultMinutes
        return saved.count == 3 ? saved : defaultMinutes
    }

    static func save(enabled: Bool, minutes: [Int]) {
        UserDefaults.standard.set(enabled, forKey: enabledKey)
        if minutes.count == 3 { UserDefaults.standard.set(minutes, forKey: minutesKey) }
    }

    static func date(fromMinutes m: Int) -> Date {
        Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
    }

    static func minutes(from date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// Вызывается из Notifier.reschedule: ставит три повторяющихся уведомления.
    static func apply(center: UNUserNotificationCenter) {
        guard enabled else { return }
        for (i, m) in minutes.enumerated() {
            let text = texts[i % texts.count]
            let content = UNMutableNotificationContent()
            content.title = text.0
            content.body = text.1
            content.sound = .default
            NotificationIcon.attach(to: content)
            var comps = DateComponents()
            comps.hour = m / 60
            comps.minute = m % 60
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            center.add(UNNotificationRequest(identifier: "study-\(i)", content: content, trigger: trigger))
        }
    }
}

// MARK: Главный экран

struct StudyHomeView: View {
    @ObservedObject private var store = StudyStore.shared
    @State private var showReminders = false
    @State private var homeAppeared = false
    private let cols = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return "Доброе утро"
        case 12..<18: return "Добрый день"
        case 18..<23: return "Добрый вечер"
        default: return "Доброй ночи"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    heroCard
                        .opacity(homeAppeared ? 1 : 0)
                        .offset(y: homeAppeared ? 0 : 18)
                        .animation(.spring(response: 0.55, dampingFraction: 0.78), value: homeAppeared)
                    statsCard
                        .opacity(homeAppeared ? 1 : 0)
                        .scaleEffect(homeAppeared ? 1 : 0.96)
                        .animation(.spring(response: 0.55, dampingFraction: 0.78).delay(0.06), value: homeAppeared)
                    HStack(spacing: 10) {
                        NavigationLink { ExamPrepView(subject: .math) } label: {
                            quickAccessTile("ОГЭ / ЕГЭ", subtitle: "Задания", icon: "star.fill", tint: .orange)
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        NavigationLink { ChessHomeView(isActive: true) } label: {
                            quickAccessTile("Шахматы", subtitle: "Тренировка", icon: "crown.fill", tint: .purple)
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                    .opacity(homeAppeared ? 1 : 0)
                    .offset(y: homeAppeared ? 0 : 10)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.10), value: homeAppeared)
                    StudyWebLinkRow(link: FIPIStudyLinks.mySchool)
                        .opacity(homeAppeared ? 1 : 0)
                        .offset(y: homeAppeared ? 0 : 12)
                        .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.12), value: homeAppeared)
                    NavigationLink { FIPIStudyResourcesView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "text.book.closed.fill").font(.title2).foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Навигаторы и материалы ФИПИ").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text("ОГЭ · ЕГЭ · демоверсии · открытые банки").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(StudySubject.allCases.indices, id: \.self) { index in
                            let s = StudySubject.allCases[index]
                            subjectTile(s)
                                .transition(.asymmetric(insertion: .scale(scale: 0.9).combined(with: .opacity), removal: .opacity))
                                .opacity(homeAppeared ? 1 : 0)
                                .offset(y: homeAppeared ? 0 : 14)
                                .animation(.spring(response: 0.5, dampingFraction: 0.76).delay(0.18 + Double(index) * 0.055), value: homeAppeared)
                        }
                    }
                    Text("Физика, русский язык, математика, история и обществознание доступны для занятий. Материалы и тренажёры постепенно расширяются.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding()
            }
            .background(BackgroundView())
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        Image(systemName: "graduationcap.fill")
                            .font(.system(size: 23, weight: .semibold))
                            .foregroundStyle(LinearGradient(colors: [Color(red: 0.38, green: 0.70, blue: 1.0), Color(red: 0.43, green: 0.35, blue: 0.98)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        Text("SchoolPlanner").font(.headline.weight(.bold)).foregroundStyle(.primary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showReminders = true } label: { Image(systemName: "bell.badge") }
                }
            }
            .sheet(isPresented: $showReminders) {
                StudyReminderSheet().presentationDetents([.medium, .large])
            }
            .onAppear {
                withAnimation(.spring(response: 0.55, dampingFraction: 0.8)) { homeAppeared = true }
            }
            // Калькулятор остаётся поверх экранов внутри NavigationStack и не закрывает учебный материал.
            .overlay { FloatingScientificCalculator() }
        }
    }

    private func quickAccessTile(_ title: String, subtitle: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [tint, tint.opacity(0.68)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 42, height: 42)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .formulaCard()
    }

    /// Приветствие «Чем сегодня займёмся?» с быстрыми действиями и целью дня.
    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(greeting)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.white.opacity(0.85))
            Text("Чем сегодня займёмся?")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white)
            HStack(spacing: 10) {
                NavigationLink {
                    PracticeSessionView(title: "Быстрый блиц", questions: Array(StudyLibrary.allQuestions().shuffled().prefix(10)))
                } label: {
                    heroButton("bolt.fill", "Быстрый блиц")
                }
                if store.wrongCount > 0 {
                    NavigationLink {
                        PracticeSessionView(title: "Работа над ошибками",
                                            questions: store.wrong(in: StudyLibrary.allQuestions()))
                    } label: {
                        heroButton("arrow.counterclockwise", "Ошибки: \(store.wrongCount)")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(min(store.answeredToday, 10)), total: 10)
                    .tint(Color.white)
                Text("Цель на день: 10 ответов. Сегодня: \(store.answeredToday)")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [
                    Color(red: 0.035, green: 0.075, blue: 0.19).opacity(0.92),
                    Color(red: 0.12, green: 0.17, blue: 0.39).opacity(0.88),
                    Color(red: 0.20, green: 0.12, blue: 0.40).opacity(0.84)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(LinearGradient(colors: [Color.white.opacity(0.26), Color.blue.opacity(0.30), Color.purple.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        }
        .shadow(color: Color.blue.opacity(0.14), radius: 18, y: 8)
    }

    private func heroButton(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title).lineLimit(1)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(LinearGradient(colors: [Color.white.opacity(0.24), Color.blue.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing), in: Capsule())
    }

    private var statsCard: some View {
        HStack {
            stat("flame.fill", Color.orange, "\(store.streak)", "дней подряд")
            Divider().frame(height: 40)
            stat("checkmark.circle.fill", Color.green, "\(store.answeredToday)", "ответов сегодня")
            Divider().frame(height: 40)
            stat("star.fill", Color.yellow, "\(store.totalCorrect)", "верных всего")
        }
        .formulaCard()
    }

    private func stat(_ icon: String, _ color: Color, _ value: String, _ title: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(color)
            Text(value).font(.title2.bold())
            Text(title).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func subjectTile(_ s: StudySubject) -> some View {
        if s.isReady {
            if s == .russian {
                NavigationLink { RussianHomeView() } label: { tileBody(s, subtitle: "ЕГЭ · словарные слова · темы 7–11") }
                    .buttonStyle(PressScaleButtonStyle())
            } else {
                NavigationLink { GradeListView(subject: s) } label: { tileBody(s, subtitle: s.gradesText) }
                    .buttonStyle(PressScaleButtonStyle())
            }
        } else if s == .english {
            // Английский пока без локального курса, но официальные материалы ОГЭ/ЕГЭ уже доступны.
            NavigationLink { ExamPrepView(subject: s) } label: { tileBody(s, subtitle: "Навигаторы и материалы ФИПИ") }
                .buttonStyle(PressScaleButtonStyle())
        } else {
            tileBody(s, subtitle: "Скоро").opacity(0.55)
        }
    }

    private func tileBody(_ s: StudySubject, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: s.icon).font(.title2).foregroundStyle(s.color)
            Text(s.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }
        .formulaCard()
    }
}

// MARK: Выбор класса

struct GradeListView: View {
    @ObservedObject private var store = StudyStore.shared
    let subject: StudySubject

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if subject == .physics {
                    NavigationLink { FormulasView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "function").font(.title2).foregroundStyle(.blue).frame(width: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Формулы и физический калькулятор").font(.headline).foregroundStyle(.primary)
                                Text("Формулы, константы, приставки СИ и вычисления").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }
                if subject != .russian {
                    NavigationLink { ExamPrepView(subject: subject) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "graduationcap.fill").font(.title2).foregroundStyle(subject.color).frame(width: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Подготовка к ОГЭ и ЕГЭ").font(.headline).foregroundStyle(.primary)
                                Text("Навигаторы, демоверсии и открытые банки ФИПИ").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }
                if subject == .history {
                    NavigationLink { HistoryConspectusView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "books.vertical.fill").font(.title2).foregroundStyle(subject.color).frame(width: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Расширенные конспекты · 7–11 классы").font(.headline).foregroundStyle(.primary)
                                Text("Дополнительные тематические статьи, вопросы и источники").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(PressScaleButtonStyle())

                    NavigationLink { StoriesListView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "book.pages").font(.title2).foregroundStyle(subject.color).frame(width: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Исторические рассказы").font(.headline).foregroundStyle(.primary)
                                Text("Короткие истории о людях и событиях").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(.plain)
                }
                ForEach(subject.grades, id: \.self) { grade in
                    gradeRow(grade)
                }
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle(subject.title)
    }

    @ViewBuilder private func gradeRow(_ grade: Int) -> some View {
        if let course = StudyLibrary.course(subject, grade: grade) {
            let all = course.allQuestions
            NavigationLink { TopicListView(subject: subject, grade: grade) } label: {
                HStack(spacing: 12) {
                    Text("\(grade)").font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(subject.color).frame(width: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(grade) класс").font(.headline).foregroundStyle(.primary)
                        Text("Тем: \(course.topics.count) · вопросов: \(all.count) · верно: \(store.solved(in: all))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .formulaCard()
            }
            .buttonStyle(PressScaleButtonStyle())
        } else {
            HStack(spacing: 12) {
                Text("\(grade)").font(.system(size: 30, weight: .bold, design: .rounded)).frame(width: 44)
                Text("Скоро").foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .formulaCard()
            .opacity(0.55)
        }
    }
}

// MARK: Темы класса

struct TopicListView: View {
    @ObservedObject private var store = StudyStore.shared
    let subject: StudySubject
    let grade: Int

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let course = StudyLibrary.course(subject, grade: grade) {
                    actions(course)
                    ForEach(course.topics) { topic in
                        NavigationLink { TopicDetailView(topic: topic, subject: subject) } label: { topicRow(topic) }
                            .buttonStyle(PressScaleButtonStyle())
                    }
                } else {
                    ContentUnavailableView("Тем пока нет", systemImage: "tray")
                }
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("\(grade) класс")
    }

    @ViewBuilder private func actions(_ course: PracticeCourse) -> some View {
        let all = course.allQuestions
        let mistakes = store.wrong(in: all)
        NavigationLink {
            PracticeSessionView(title: "Блиц · \(grade) класс", questions: Array(all.shuffled().prefix(10)))
        } label: {
            actionRow("Блиц: 10 случайных вопросов", "Вопросы по всем темам класса", "bolt.fill", Color.yellow)
        }
        .buttonStyle(.plain)

        if !mistakes.isEmpty {
            NavigationLink {
                PracticeSessionView(title: "Работа над ошибками", questions: mistakes)
            } label: {
                actionRow("Работа над ошибками", "Вопросов к повторению: \(mistakes.count)", "arrow.counterclockwise", Color.red)
            }
            .buttonStyle(.plain)
        }
    }

    private func actionRow(_ title: String, _ sub: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(color).frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(sub).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .formulaCard()
    }

    private func topicRow(_ topic: PracticeTopic) -> some View {
        HStack(spacing: 12) {
            Image(systemName: topic.icon).font(.title3).foregroundStyle(subject.color).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(topic.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Text("Верно: \(store.solved(in: topic.questions)) из \(topic.questions.count)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
        .formulaCard()
    }
}

// MARK: Тема

struct TopicDetailView: View {
    @ObservedObject private var store = StudyStore.shared
    let topic: PracticeTopic
    let subject: StudySubject

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(topic.title, systemImage: topic.icon).font(.title2.bold())

                if let article = topic.article, !article.isEmpty {
                    Text("Подробное объяснение").font(.headline)
                    ForEach(article) { section in
                        VStack(alignment: .leading, spacing: 9) {
                            Text(section.heading).font(.headline)
                            if let paragraphs = section.paragraphs {
                                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                                    Text(paragraph).font(.body).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if let bullets = section.bullets {
                                ForEach(Array(bullets.enumerated()), id: \.offset) { i, bullet in
                                    HStack(alignment: .top, spacing: 8) {
                                        Text("\(i + 1).").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                                        Text(bullet).font(.body).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                        .formulaCard()
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Коротко о главном").font(.headline)
                        Text(topic.summary).font(.body)
                    }
                    .formulaCard()
                }

                if let exercises = topic.spellingExercises, !exercises.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(subject == .russian ? "Тренировка: вставь букву" : "Практика написания")
                            .font(.headline)
                        Text("В каждом слове пропущена одна буква. Впиши её, проверь ответ и прочитай объяснение правила.")
                            .font(.footnote).foregroundStyle(.secondary)
                        NavigationLink {
                            LetterPracticeView(title: topic.title, exercises: exercises)
                        } label: {
                            Label("Вставить пропущенную букву", systemImage: "character.cursor.ibeam")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    .formulaCard()
                }

                if let notes = topic.notes, !notes.isEmpty {
                    Text("Конспекты").font(.headline)
                    ForEach(notes, id: \.self) { n in
                        DisclosureGroup {
                            Text(n.body).font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 6)
                        } label: {
                            Label(n.title, systemImage: "doc.text").font(.subheadline.weight(.semibold))
                        }
                        .formulaCard()
                    }
                }

                if let examples = topic.examples, !examples.isEmpty {
                    Text("Разбор задач").font(.headline)
                    ForEach(examples, id: \.self) { e in
                        exampleCard(e)
                    }
                }

                NavigationLink { TopicSourceLinksView(subject: subject) } label: {
                    Label("Источники ФИПИ по предмету", systemImage: "link")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Text("Верно отвечено: \(store.solved(in: topic.questions)) из \(topic.questions.count)")
                    .font(.footnote).foregroundStyle(.secondary)

                NavigationLink {
                    PracticeSessionView(title: topic.title, questions: topic.questions)
                } label: {
                    Text("Начать тренировку").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Тема")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension TopicDetailView {
    fileprivate func exampleCard(_ e: StudyExample) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(e.title, systemImage: "pencil.and.list.clipboard").font(.subheadline.weight(.semibold))
            Text(e.task).font(.callout)
            ForEach(Array(e.steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(i + 1).").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    Text(step).font(.callout)
                }
            }
            Text("Ответ: \(e.answer)").font(.callout.weight(.semibold)).foregroundStyle(Color.green)
        }
        .formulaCard()
    }
}

// MARK: Исторические рассказы

struct StoriesListView: View {
    private let stories = StudyLibrary.stories()

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(stories) { story in
                    NavigationLink { StoryDetailView(story: story) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(story.title).font(.headline).foregroundStyle(.primary)
                            Text(story.era).font(.caption).foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Рассказы")
    }
}

struct StoryDetailView: View {
    let story: StudyStory

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(story.era).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(story.title).font(.title2.bold())
                Text(story.text).font(.body).lineSpacing(5)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(BackgroundView())
        .navigationTitle("Рассказ")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Тренировка (блиц-опрос)

private struct ShownQuestion: Identifiable {
    let id: String
    let text: String
    let options: [String]
    let correct: Int
    let explain: String
    let source: PracticeQuestion

    init(_ q: PracticeQuestion) {
        let order = Array(q.options.indices).shuffled()
        id = q.id
        text = q.q
        options = order.map { q.options[$0] }
        correct = order.firstIndex(of: q.answer) ?? 0
        explain = q.explain
        source = q
    }
}

struct PracticeSessionView: View {
    @ObservedObject private var store = StudyStore.shared
    let title: String
    let questions: [PracticeQuestion]

    @State private var items: [ShownQuestion] = []
    @State private var index = 0
    @State private var picked: Int?
    @State private var score = 0
    @State private var missed: [PracticeQuestion] = []
    @State private var finished = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if finished {
                    resultView
                } else if index < items.count {
                    questionView(items[index])
                } else {
                    ContentUnavailableView("Нет вопросов", systemImage: "questionmark.circle")
                }
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if items.isEmpty { start(questions) } }
    }

    @ViewBuilder private func questionView(_ item: ShownQuestion) -> some View {
        ProgressView(value: Double(index), total: Double(max(items.count, 1)))
        Text("Вопрос \(index + 1) из \(items.count)").font(.footnote).foregroundStyle(.secondary)
        Text(item.text).font(.title3.bold())
        ForEach(item.options.indices, id: \.self) { i in
            Button { choose(i, item) } label: {
                Text(item.options[i])
                    .font(.system(size: 17, weight: .medium))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(optionColor(i, item), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .disabled(picked != nil)
        }
        if let p = picked {
            Label(p == item.correct ? "Верно!" : "Неверно",
                  systemImage: p == item.correct ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.headline)
                .foregroundStyle(p == item.correct ? Color.green : Color.red)
            Text(item.explain).font(.callout).foregroundStyle(.secondary)
            Button(index + 1 < items.count ? "Дальше" : "Результат") { next() }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    private var resultView: some View {
        VStack(spacing: 14) {
            Image(systemName: score * 10 >= items.count * 8 ? "trophy.fill" : "flag.checkered")
                .font(.system(size: 54)).foregroundStyle(Color.yellow)
            Text("\(score) из \(items.count)").font(.system(size: 44, weight: .bold, design: .rounded))
            Text(score * 10 >= items.count * 8 ? "Отлично!" :
                    (score * 2 >= items.count ? "Неплохо, можно лучше" : "Загляните в теорию темы и попробуйте ещё"))
                .foregroundStyle(.secondary)
            if !missed.isEmpty {
                Button("Повторить ошибки (\(missed.count))") { start(missed) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            Button("Пройти заново") { start(questions) }
                .buttonStyle(.bordered).controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
    }

    private func optionColor(_ i: Int, _ item: ShownQuestion) -> Color {
        guard let p = picked else { return Color.primary.opacity(0.08) }
        if i == item.correct { return Color.green.opacity(0.35) }
        if i == p { return Color.red.opacity(0.35) }
        return Color.primary.opacity(0.05)
    }

    private func choose(_ i: Int, _ item: ShownQuestion) {
        guard picked == nil else { return }
        picked = i
        let ok = i == item.correct
        if ok { score += 1 } else { missed.append(item.source) }
        store.record(item.id, correct: ok)
    }

    private func next() {
        if index + 1 < items.count {
            index += 1
            picked = nil
        } else {
            finished = true
        }
    }

    private func start(_ list: [PracticeQuestion]) {
        items = list.shuffled().map { ShownQuestion($0) }
        index = 0
        picked = nil
        score = 0
        missed = []
        finished = false
    }
}

// MARK: Настройка напоминаний

struct StudyReminderSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var enabled = StudyReminders.enabled
    @State private var times: [Date] = StudyReminders.minutes.map { StudyReminders.date(fromMinutes: $0) }
    @State private var confirmReset = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Напоминать о занятиях", isOn: $enabled)
                    if enabled {
                        ForEach(times.indices, id: \.self) { i in
                            DatePicker("Напоминание \(i + 1)", selection: $times[i], displayedComponents: .hourAndMinute)
                        }
                    }
                } footer: {
                    Text("Три раза в день приходит короткое напоминание позаниматься. Время можно изменить.")
                }
                Section {
                    Button("Сбросить прогресс", role: .destructive) { confirmReset = true }
                }
            }
            .navigationTitle("Напоминания")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
            .onChange(of: enabled) { _, _ in apply() }
            .onChange(of: times) { _, _ in apply() }
            .confirmationDialog("Сбросить весь прогресс по предметам?", isPresented: $confirmReset,
                                titleVisibility: .visible) {
                Button("Сбросить", role: .destructive) { StudyStore.shared.resetAll() }
            }
        }
    }

    private func apply() {
        StudyReminders.save(enabled: enabled, minutes: times.map { StudyReminders.minutes(from: $0) })
        Notifier.reschedule(model.data)
    }
}
