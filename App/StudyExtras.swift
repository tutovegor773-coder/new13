import SwiftUI
import SafariServices
import WebKit
import QuickLook

// MARK: - Мягкая анимация нажатия

struct PressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.955 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .brightness(configuration.isPressed ? 0.035 : 0)
            .rotation3DEffect(.degrees(configuration.isPressed ? 1.2 : 0), axis: (x: 1, y: 0, z: 0))
            .animation(.interactiveSpring(response: 0.32, dampingFraction: 0.58, blendDuration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Встроенный браузер с постоянными вкладками и историей

private struct BrowserHistoryEntry: Codable, Identifiable {
    var id = UUID()
    let title: String
    let url: String
    let visitedAt: Date
}

@MainActor
private final class BrowserTab: ObservableObject, Identifiable {
    let id: UUID
    @Published var webView: WKWebView
    @Published var title: String
    @Published var currentURL: String
    @Published var savedScrollY: CGFloat
    var navigationDelegate: BrowserNavigationDelegate?
    var isLoaded = false

    init(id: UUID = UUID(), title: String = "Новая вкладка", url: String = "about:blank", scrollY: CGFloat = 0) {
        self.id = id
        self.title = title
        self.currentURL = url
        self.savedScrollY = max(0, scrollY)
        self.webView = WKWebView(frame: .zero)
    }
}

@MainActor
private final class BrowserStore: ObservableObject {
    static let shared = BrowserStore()
    @Published private(set) var tabs: [BrowserTab] = []
    @Published var selectedTabID: UUID?
    @Published private(set) var history: [BrowserHistoryEntry] = []

    private let storageKey = "schoolplanner.browser.state.v1"
    private var saveTask: Task<Void, Never>?

    private struct SavedState: Codable {
        struct SavedTab: Codable {
            let id: UUID
            let title: String
            let url: String
            let scrollY: CGFloat?
        }
        let tabs: [SavedTab]
        let selectedTabID: UUID?
        let history: [BrowserHistoryEntry]
    }

    private init() {
        restore()
        if tabs.isEmpty {
            createTab(url: nil, title: "Стартовая страница")
        } else if let selectedTab {
            loadIfNeeded(selectedTab)
        }
    }

    var selectedTab: BrowserTab? { tabs.first { $0.id == selectedTabID } }

    func open(_ rawURL: String) {
        createTab(url: rawURL, title: URL(string: rawURL)?.host ?? "Новая вкладка")
    }

    @discardableResult
    func createTab(url: String?, title: String = "Новая вкладка") -> BrowserTab {
        if let current = selectedTab { unload(current) }
        let tab = BrowserTab(title: title, url: url ?? "about:blank")
        tabs.insert(tab, at: 0)
        selectedTabID = tab.id
        loadIfNeeded(tab)
        save()
        return tab
    }

    func select(_ tab: BrowserTab) {
        guard selectedTabID != tab.id else { return }
        if let current = selectedTab { unload(current) }
        selectedTabID = tab.id
        loadIfNeeded(tab)
        save()
    }

    func close(_ tab: BrowserTab) {
        let wasSelected = selectedTabID == tab.id
        unload(tab)
        tabs.removeAll { $0.id == tab.id }
        if wasSelected {
            selectedTabID = tabs.first?.id
            if let next = selectedTab { loadIfNeeded(next) }
        }
        if tabs.isEmpty {
            createTab(url: nil, title: "Стартовая страница")
        } else {
            save()
        }
    }

    private func configure(_ tab: BrowserTab) {
        let delegate = BrowserNavigationDelegate(tab: tab, store: self)
        tab.navigationDelegate = delegate
        tab.webView.navigationDelegate = delegate
        tab.webView.uiDelegate = delegate
        tab.isLoaded = true
    }

    private func loadIfNeeded(_ tab: BrowserTab) {
        guard !tab.isLoaded else { return }
        configure(tab)
        guard tab.currentURL != "about:blank", let address = URL(string: tab.currentURL) else { return }
        tab.webView.load(URLRequest(url: address))
    }

    /// Сохраняет адрес и прокрутку активной страницы, затем освобождает её WebKit-содержимое.
    /// Вкладка остаётся в списке и восстановится при следующем выборе.
    private func unload(_ tab: BrowserTab) {
        if let url = tab.webView.url, url.scheme != "about" {
            tab.currentURL = url.absoluteString
            if let title = tab.webView.title, !title.isEmpty { tab.title = title }
        }
        tab.savedScrollY = max(0, tab.webView.scrollView.contentOffset.y)
        tab.webView.stopLoading()
        tab.webView.navigationDelegate = nil
        tab.webView.uiDelegate = nil
        tab.navigationDelegate = nil
        tab.webView = WKWebView(frame: .zero)
        tab.isLoaded = false
        save()
    }

    func recordNavigation(for tab: BrowserTab, url: URL, title: String?) {
        if tab.currentURL != url.absoluteString { tab.savedScrollY = 0 }
        tab.currentURL = url.absoluteString
        tab.title = (title?.isEmpty == false ? title! : url.host) ?? "Страница"
        if history.first?.url != url.absoluteString {
            history.insert(BrowserHistoryEntry(title: tab.title, url: url.absoluteString, visitedAt: Date()), at: 0)
            if history.count > 500 { history = Array(history.prefix(500)) }
        }
        save()
    }

    func openHistoryEntry(_ entry: BrowserHistoryEntry) {
        createTab(url: entry.url, title: entry.title)
    }

    func recordScroll(for tab: BrowserTab, offset: CGFloat) {
        let safeOffset = max(0, offset)
        guard abs(tab.savedScrollY - safeOffset) >= 24 else { return }
        tab.savedScrollY = safeOffset
        save()
    }

    func clearHistory() {
        history.removeAll()
        save()
    }

    func resumeSelectedTab() {
        if let tab = selectedTab { loadIfNeeded(tab) }
    }

    func suspendSelectedTab() {
        if let tab = selectedTab, tab.isLoaded { unload(tab) }
        // При уходе со страницы сохраняем состояние сразу, не ожидая debounce.
        saveImmediately()
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let state = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        history = state.history
        for saved in state.tabs {
            tabs.append(BrowserTab(id: saved.id, title: saved.title, url: saved.url, scrollY: saved.scrollY ?? 0))
        }
        selectedTabID = state.selectedTabID.flatMap { id in tabs.first(where: { $0.id == id })?.id } ?? tabs.first?.id
    }

    /// Прокрутка WKWebView может вызывать обновления часто. Объединяем записи в UserDefaults.
    private func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    private func saveImmediately() {
        saveTask?.cancel()
        saveTask = nil
        persist()
    }

    private func persist() {
        let state = SavedState(
            tabs: tabs.map { .init(id: $0.id, title: $0.title, url: $0.currentURL, scrollY: $0.savedScrollY) },
            selectedTabID: selectedTabID,
            history: history
        )
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}

@MainActor
private final class BrowserNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var tab: BrowserTab?
    weak var store: BrowserStore?

    init(tab: BrowserTab, store: BrowserStore) {
        self.tab = tab
        self.store = store
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let tab, let url = webView.url else { return }
        store?.recordNavigation(for: tab, url: url, title: webView.title)
        let y = max(0, tab.savedScrollY)
        if y > 0 {
            webView.evaluateJavaScript("window.scrollTo(0, \(Int(y)));", completionHandler: nil)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let tab, tab.currentURL != "about:blank", let url = URL(string: tab.currentURL) else { return }
        webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil, let store else { return nil }
        let newTab = store.createTab(url: nil)
        if let url = navigationAction.request.url {
            newTab.webView.load(URLRequest(url: url))
        }
        return newTab.webView
    }
}

private struct BrowserWebView: UIViewRepresentable {
    let tab: BrowserTab

    func makeCoordinator() -> Coordinator { Coordinator(tab: tab, store: BrowserStore.shared) }

    func makeUIView(context: Context) -> WKWebView {
        tab.webView.scrollView.delegate = context.coordinator
        return tab.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let target = CGPoint(x: 0, y: max(0, tab.savedScrollY))
        if abs(uiView.scrollView.contentOffset.y - target.y) > 24, target.y > 0 {
            DispatchQueue.main.async { uiView.scrollView.setContentOffset(target, animated: false) }
        }
    }

    @MainActor fileprivate final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var tab: BrowserTab?
        weak var store: BrowserStore?
        private var lastSave = Date.distantPast

        init(tab: BrowserTab, store: BrowserStore) {
            self.tab = tab
            self.store = store
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { saveOffset(scrollView) }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { saveOffset(scrollView) }
        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { saveOffset(scrollView) }

        private func saveOffset(_ scrollView: UIScrollView) {
            guard Date().timeIntervalSince(lastSave) > 0.25, let tab else { return }
            lastSave = Date()
            store?.recordScroll(for: tab, offset: scrollView.contentOffset.y)
        }
    }
}

private struct BrowserView: View {
    @ObservedObject private var browser = BrowserStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showHistory = false
    @State private var confirmClearHistory = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(browser.tabs) { tab in
                            HStack(spacing: 6) {
                                Button { browser.select(tab) } label: {
                                    Text(tab.title).lineLimit(1).frame(maxWidth: 130)
                                        .font(.caption.weight(browser.selectedTabID == tab.id ? .bold : .medium))
                                        .foregroundStyle(browser.selectedTabID == tab.id ? Color.primary : Color.secondary)
                                }
                                Button { browser.close(tab) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(browser.selectedTabID == tab.id ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.09), in: Capsule())
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 9)
                }
                Divider()
                if let tab = browser.selectedTab {
                    BrowserWebView(tab: tab).id(tab.id)
                } else {
                    ContentUnavailableView("Нет открытых вкладок", systemImage: "safari")
                }
                Divider()
                HStack(spacing: 30) {
                    Button { browser.selectedTab?.webView.goBack() } label: { Image(systemName: "chevron.left") }
                        .disabled(browser.selectedTab?.webView.canGoBack != true)
                    Button { browser.selectedTab?.webView.goForward() } label: { Image(systemName: "chevron.right") }
                        .disabled(browser.selectedTab?.webView.canGoForward != true)
                    Button { browser.selectedTab?.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                    Spacer()
                    Button { showHistory = true } label: { Label("История", systemImage: "clock.arrow.circlepath").font(.subheadline) }
                    Button { _ = browser.createTab(url: nil) } label: { Image(systemName: "plus.circle.fill").font(.title2) }
                }
                .buttonStyle(.plain).padding(.horizontal, 18).padding(.vertical, 12)
            }
            .navigationTitle("Браузер")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
            .sheet(isPresented: $showHistory) {
                NavigationStack {
                    List {
                        if browser.history.isEmpty {
                            ContentUnavailableView("История пуста", systemImage: "clock", description: Text("Посещённые страницы появятся здесь."))
                        }
                        ForEach(browser.history) { entry in
                        Button {
                            browser.openHistoryEntry(entry)
                            showHistory = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(entry.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(entry.visitedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                        }.buttonStyle(.plain)
                        }
                    }
                    .navigationTitle("История посещений")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Очистить", role: .destructive) { confirmClearHistory = true }
                                .disabled(browser.history.isEmpty)
                        }
                        ToolbarItem(placement: .topBarTrailing) { Button("Готово") { showHistory = false } }
                    }
                    .confirmationDialog("Очистить всю историю посещений?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
                        Button("Очистить историю", role: .destructive) { browser.clearHistory() }
                        Button("Отмена", role: .cancel) { }
                    }
                }
            }
            .onAppear { browser.resumeSelectedTab() }
            .onDisappear { browser.suspendSelectedTab() }
        }
    }
}

struct StudyWebLink: Identifiable, Hashable {
    let title: String
    let subtitle: String
    let url: String
    var id: String { url }
}

struct StudyWebLinkRow: View {
    let link: StudyWebLink
    @State private var showBrowser = false

    var body: some View {
        Button {
            BrowserStore.shared.open(link.url)
            showBrowser = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "safari")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(link.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(link.subtitle).font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .formulaCard()
        }
        .buttonStyle(PressScaleButtonStyle())
        .fullScreenCover(isPresented: $showBrowser) { BrowserView() }
    }
}

enum FIPIStudyLinks {
    static let egeNavigator = StudyWebLink(title: "Навигатор подготовки к ЕГЭ", subtitle: "Рекомендации и темы по всем предметам", url: "https://fipi.ru/navigator-podgotovki/navigator-ege")
    static let ogeNavigator = StudyWebLink(title: "Навигатор подготовки к ОГЭ", subtitle: "Материалы для самостоятельной подготовки", url: "https://fipi.ru/navigator-podgotovki/navigator-oge")
    static let egeDemos = StudyWebLink(title: "Демоверсии ЕГЭ · 2027", subtitle: "Утверждённые демоверсии, спецификации и кодификаторы", url: "https://fipi.ru/ege/demoversii-specifikacii-kodifikatory")
    static let ogeDemos = StudyWebLink(title: "Демоверсии ОГЭ · 2027", subtitle: "Утверждённые демоверсии, спецификации и кодификаторы", url: "https://fipi.ru/oge/demoversii-specifikacii-kodifikatory")
    static let historyRussia = StudyWebLink(title: "История России · Президентская библиотека", subtitle: "Материалы по эпохам от Древней Руси до современной России", url: "https://www.prlib.ru/additional_education/history_Russia")
    static let historyCollection = StudyWebLink(title: "Исторические документы и коллекции", subtitle: "Конституции, архивные документы и материалы для самостоятельной работы", url: "https://www.prlib.ru/education/collection/history")
    static let historyStandard = StudyWebLink(title: "Историко-культурный стандарт", subtitle: "Тематические ориентиры курса отечественной истории", url: "https://k.historyrussia.org/home-old.html?catid=122&id=365%3Aistoriko-kulturnyj-standart&view=article")
    static let egeBank = StudyWebLink(title: "Открытый банк заданий ЕГЭ", subtitle: "Официальный банк ФИПИ", url: "https://fipi.ru/ege/otkrytyy-bank-zadaniy-ege")
    static let egeVideoConsultations = StudyWebLink(title: "Видеоконсультации разработчиков КИМ ЕГЭ", subtitle: "Официальные видеоматериалы ФИПИ", url: "https://fipi.ru/ege/videokonsultatsii-razrabotchikov-kim-yege")
    static let ogeBank = StudyWebLink(title: "Открытый банк заданий ОГЭ", subtitle: "Официальный банк ФИПИ", url: "https://fipi.ru/oge/otkrytyy-bank-zadaniy-oge")
    static let egeRussianStress = StudyWebLink(title: "Орфоэпический список ФИПИ · 2026", subtitle: "Официальный PDF: фонетика и орфоэпия", url: "https://doc.fipi.ru/navigator-podgotki/navigator-ege/2026/ru-1-fonetika.pdf")
    static let mySchool = StudyWebLink(title: "Госуслуги · Моя школа", subtitle: "Электронный дневник, расписание и школьные материалы · официальный портал", url: "https://www.gosuslugi.ru/myschool")

    static let dictionaries = [
        StudyWebLink(title: "Грамота.ру — словари", subtitle: "Каталог нормативных и справочных словарей", url: "https://gramota.ru/biblioteka"),
        StudyWebLink(title: "Орфографический словарь: ударение и произношение", subtitle: "Проверка нормативного написания и произношения", url: "https://gramota.ru/biblioteka/slovari/russkij-orfograficheskij-slovar/udarenie-proiznoshenie"),
        StudyWebLink(title: "Русское словесное ударение", subtitle: "Справочник по постановке ударения", url: "https://gramota.ru/biblioteka/slovari/russkoe-slovesnoe-udarenie/udareniya"),
        StudyWebLink(title: "Словарь трудностей русского языка", subtitle: "Сложные случаи употребления и грамматические нормы", url: "https://gramota.ru/biblioteka/slovari/slovar-trudnostej-russkogo-yazyka")
    ]
}

// MARK: - Главный экран русского языка: ровно три раздела

struct RussianHomeView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Выбери направление подготовки")
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)

                NavigationLink { RussianEGEView() } label: {
                    russianTile("Подготовка к ЕГЭ", subtitle: "Материалы из архива, задания и официальные источники", icon: "graduationcap.fill", color: .red)
                }
                .buttonStyle(PressScaleButtonStyle())

                NavigationLink { RussianVocabularyView() } label: {
                    russianTile("Словарные слова", subtitle: "Написание, ударения и ссылки на словари", icon: "text.book.closed.fill", color: .orange)
                }
                .buttonStyle(PressScaleButtonStyle())

                NavigationLink { GradeListView(subject: .russian) } label: {
                    russianTile("Темы · 7–11 классы", subtitle: "Статьи, правила, примеры и тренировка", icon: "books.vertical.fill", color: .blue)
                }
                .buttonStyle(PressScaleButtonStyle())
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Русский язык")
    }

    private func russianTile(_ title: String, subtitle: String, icon: String, color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(color).frame(width: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
        .formulaCard()
    }
}

// MARK: - Файлы русского ЕГЭ из присланного архива

private struct RussianExamDocument: Identifiable {
    let id: String
    let title: String
    let file: String
    let ext: String
    let description: String

    var resourceName: String { file }
}

struct RussianEGEView: View {
    @State private var previewURL: URL?

    private let documents: [RussianExamDocument] = [
        .init(id: "r1", title: "Задание 1. Средства связи предложений", file: "ege_rus_task_1_communication", ext: "docx", description: "Материал из загруженного архива"),
        .init(id: "r4a", title: "Задание 4. Справочник по ударениям", file: "ege_rus_task_4_stress_reference", ext: "pdf", description: "Материал из загруженного архива"),
        .init(id: "r4b", title: "Задание 4. Теория орфоэпии", file: "ege_rus_task_4_stress_theory", ext: "doc", description: "Материал из загруженного архива"),
        .init(id: "r4c", title: "Задание 4. Словарь ударений", file: "ege_rus_task_4_stress_dictionary", ext: "pdf", description: "Материал из загруженного архива"),
        .init(id: "r5", title: "Задание 5. Паронимы", file: "ege_rus_task_5_paronyms", ext: "doc", description: "Материал из загруженного архива"),
        .init(id: "r6a", title: "Задание 6. Словарь плеоназмов", file: "ege_rus_task_6_pleonasm_dictionary", ext: "pdf", description: "Материал из загруженного архива"),
        .init(id: "r6b", title: "Задание 6. Лексические нормы", file: "ege_rus_task_6_lexical_norms", ext: "docx", description: "Материал из загруженного архива"),
        .init(id: "r7a", title: "Задание 7. Формы имён существительных", file: "ege_rus_task_7_noun_forms", ext: "pdf", description: "Материал из загруженного архива"),
        .init(id: "r7b", title: "Задание 7. Грамматические нормы: теория", file: "ege_rus_task_7_grammar_theory", ext: "pdf", description: "Материал из загруженного архива"),
        .init(id: "r8", title: "Задание 8. Синтаксические нормы", file: "ege_rus_task_8_syntax_theory", ext: "pdf", description: "Материал из загруженного архива"),
        .init(id: "r9", title: "Задание 9. Словарные слова", file: "ege_rus_task_9_dictionary_words", ext: "docx", description: "Материал из загруженного архива")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Материалы из твоего архива")
                        .font(.headline)
                    Text("Все 11 документов включены в проект приложения. Нажми на файл, чтобы открыть его во встроенном просмотрщике iOS.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .formulaCard()

                ForEach(documents) { doc in
                    Button {
                        if let url = Bundle.main.url(forResource: doc.resourceName, withExtension: doc.ext) {
                            previewURL = url
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: doc.ext == "pdf" ? "doc.richtext.fill" : "doc.text.fill")
                                .font(.title2).foregroundStyle(.red).frame(width: 36)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(doc.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text("\(doc.ext.uppercased()) · \(doc.description)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right.square").foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }

                NavigationLink { RussianWritingTemplatesView() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "text.book.closed.fill")
                            .font(.title2).foregroundStyle(.white)
                            .frame(width: 46, height: 46)
                            .background(Color.red.gradient, in: RoundedRectangle(cornerRadius: 13))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Шаблоны сочинений")
                                .font(.headline).foregroundStyle(.primary)
                            Text("Итоговое сочинение и задание 27 ЕГЭ · пошаговый план")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .formulaCard()
                }
                .buttonStyle(PressScaleButtonStyle())

                Text("Официальные материалы и актуальные требования")
                    .font(.headline).padding(.top, 8)
                StudyWebLinkRow(link: FIPIStudyLinks.egeNavigator)
                StudyWebLinkRow(link: FIPIStudyLinks.egeDemos)
                StudyWebLinkRow(link: FIPIStudyLinks.egeBank)
                StudyWebLinkRow(link: FIPIStudyLinks.egeRussianStress)
                Text("Список ударений внутри приложения помечен годом источника: ФИПИ · 2026. Перед экзаменом сверяй его с последней публикацией ФИПИ.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Подготовка к ЕГЭ")
        .navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($previewURL)
    }
}

// MARK: - Пошаговые шаблоны письменных работ по русскому языку

struct RussianWritingTemplatesView: View {
    private struct StepItem: Identifiable {
        let id: Int
        let title: String
        let purpose: String
        let scaffold: String
        let check: String
    }

    private let finalEssay: [StepItem] = [
        .init(id: 1, title: "Разберите тему", purpose: "Выдели ключевые слова и пойми, на какой вопрос нужно ответить. Не начинай писать, пока не сформулировал собственную мысль.", scaffold: "Вопрос темы заставляет задуматься о том, …", check: "Вступление отвечает именно на тему, а не пересказывает её другими словами."),
        .init(id: 2, title: "Сформулируйте тезис", purpose: "Дай прямой ответ на вопрос темы. Тезис должен быть конкретным и его можно будет подтвердить литературным аргументом.", scaffold: "Я считаю, что …, потому что …", check: "Тезис выражает твою позицию и не противоречит дальнейшим аргументам."),
        .init(id: 3, title: "Подберите литературный пример № 1", purpose: "Назови произведение и автора. Укажи конкретного героя или эпизод, который действительно связан с темой.", scaffold: "Эта мысль раскрывается в произведении … автора … . Например, …", check: "Есть не только название произведения, но и конкретная деталь, подтверждающая тезис."),
        .init(id: 4, title: "Объясните пример", purpose: "Покажи, почему выбранный эпизод подтверждает твою мысль. Не оставляй пример без анализа.", scaffold: "Этот эпизод показывает, что … . Следовательно, …", check: "После примера есть объяснение его связи с темой."),
        .init(id: 5, title: "Добавьте второй аргумент", purpose: "Подбери второй литературный аргумент или развей рассуждение через другое произведение. Не повторяй тот же сюжет и ту же мысль.", scaffold: "Похожая проблема раскрывается в произведении … . Герой …, потому что …", check: "Второй пример самостоятельный, точный и пояснён."),
        .init(id: 6, title: "Сделайте вывод", purpose: "Вернись к вопросу темы и сформулируй итог. Не добавляй новую проблему в последнем абзаце.", scaffold: "Таким образом, … . Значит, …", check: "Вывод логично следует из тезиса и аргументов."),
        .init(id: 7, title: "Проверьте работу", purpose: "Проверь факты о произведениях, имена и фамилии, логику абзацев, повторы, орфографию и пунктуацию.", scaffold: "Проверка: тема → тезис → литературный аргумент → пояснение → второй аргумент → вывод.", check: "Минимум — 250 слов. Работа менее 250 слов не засчитывается по критериям; проверь актуальные требования ФИПИ перед сдачей."),
    ]

    private let ogeEssay: [StepItem] = [
        .init(id: 1, title: "Сформулируйте тезис", purpose: "Ответь на вопрос задания и сформулируй главную мысль, которую будешь доказывать текстом.", scaffold: "Я думаю, что …", check: "Тезис прямо отвечает на поставленный вопрос."),
        .init(id: 2, title: "Пример из текста № 1 и пояснение", purpose: "Укажи конкретный эпизод или фрагмент. Сразу после него объясни, как пример раскрывает тезис.", scaffold: "В тексте говорится о … . Этот пример показывает, что …", check: "Пример не просто назван — его значение пояснено."),
        .init(id: 3, title: "Пример из текста № 2 и пояснение", purpose: "Приведи другой самостоятельный пример из того же текста и обязательно поясни его.", scaffold: "Также автор обращает внимание на … . Это помогает понять, что …", check: "Второй пример отличается от первого и тоже пояснён."),
        .init(id: 4, title: "Свяжите примеры с тезисом", purpose: "Сделай вывод о том, как оба примера подтверждают твою мысль. Не ограничивайся их пересказом.", scaffold: "Оба примера убеждают читателя в том, что …", check: "Пояснения показывают логическую связь между примерами и тезисом."),
        .init(id: 5, title: "Проверьте сочинение", purpose: "Убедись, что работа построена последовательно и написана грамотно.", scaffold: "Тезис → пример 1 + пояснение → пример 2 + пояснение → вывод.", check: "В модели ОГЭ-2027 пояснение примеров обязательно; оно отдельно учитывается при оценивании."),
    ]

    private let egeEssay: [StepItem] = [
        .init(id: 1, title: "Определите проблему исходного текста", purpose: "Сформулируй вопрос, над которым размышляет автор. Не подменяй проблему общей темой текста.", scaffold: "В предложенном тексте автор поднимает проблему: …", check: "Проблема сформулирована как вопрос или чёткое смысловое утверждение."),
        .init(id: 2, title: "Передайте позицию автора", purpose: "Объясни, как автор отвечает на поставленную проблему. Подтверди это содержанием текста.", scaffold: "Позиция автора заключается в том, что …", check: "Позиция не пересказывает тему и не выдаёт мнение ученика за авторское."),
        .init(id: 3, title: "Приведите пример-иллюстрацию № 1", purpose: "Укажи конкретный фрагмент, ситуацию или поступок из текста. После него объясни, что именно этот пример показывает.", scaffold: "Например, автор обращает внимание на … . Этот пример показывает, что …", check: "Есть конкретная иллюстрация и отдельное пояснение её значения."),
        .init(id: 4, title: "Приведите пример-иллюстрацию № 2", purpose: "Найди другой пример из текста, который дополняет или противопоставляет первый. Не повторяй тот же эпизод.", scaffold: "Кроме того, в тексте говорится о … . Это позволяет понять, что …", check: "Второй пример самостоятельный и связан с тем же вопросом."),
        .init(id: 5, title: "Объясните смысловую связь примеров", purpose: "Назови связь между примерами и раскрой её: противопоставление, причина и следствие, дополнение, сопоставление и т. п.", scaffold: "Оба примера связаны отношением … . Первый …, а второй … . Благодаря этому автор подчёркивает …", check: "Недостаточно назвать связь — нужно объяснить, что именно сопоставляется или противопоставляется."),
        .init(id: 6, title: "Выразите своё отношение", purpose: "Согласись или не согласись с автором и обоснуй позицию. Приведи уместный пример из читательского, историко-культурного или жизненного опыта.", scaffold: "Я согласен(на) с автором, потому что … . Это подтверждает …", check: "Есть собственная позиция и конкретный аргумент, а не только фраза «я согласен»."),
        .init(id: 7, title: "Сделайте вывод и проверьте текст", purpose: "Сверь сочинение с исходной проблемой, проверь логические переходы и грамотность.", scaffold: "Итак, … . Именно поэтому важно …", check: "Объём — не менее 150 слов. Сохрани точность цитирования и не искажай факты исходного текста."),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Пиши по шагам — один смысловой блок за раз")
                        .font(.title2.bold())
                    Text("Это учебные каркасы, а не готовые сочинения. Заполняй их содержанием темы или исходного текста и обязательно поясняй каждый пример.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .formulaCard()

                templateBlock(title: "Итоговое сочинение", subtitle: "Тезис и литературные аргументы", steps: finalEssay)
                templateBlock(title: "ОГЭ · задание 13", subtitle: "Тезис, два примера из текста и пояснения", steps: ogeEssay)
                templateBlock(title: "ЕГЭ · задание 27", subtitle: "Проблема, позиция автора, два примера и их связь", steps: egeEssay)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Что нельзя забыть")
                        .font(.headline)
                    checklistRow("Не придумывай эпизоды, цитаты или факты о произведении.")
                    checklistRow("После каждого примера обязательно объясни, как он доказывает мысль.")
                    checklistRow("В задании 27 обязательно поясни смысловую связь двух примеров.")
                    checklistRow("Перед сдачей проверь объём, логику и грамотность.")
                }
                .formulaCard()

                StudyWebLinkRow(link: FIPIStudyLinks.egeDemos)
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Шаблоны сочинений")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func templateBlock(title: String, subtitle: String, steps: [StepItem]) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title).font(.title3.bold())
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
            ForEach(steps) { step in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .top, spacing: 9) {
                        Text("\(step.id)")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Color.accentColor.gradient, in: Circle())
                        Text(step.title).font(.headline)
                    }
                    Text(step.purpose).font(.body).fixedSize(horizontal: false, vertical: true)
                    Text("Заготовка фразы")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(step.scaffold)
                        .font(.body).italic().fixedSize(horizontal: false, vertical: true)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    Label(step.check, systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(13)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .formulaCard()
    }

    private func checklistRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Словарные слова и ударения

struct RussianVocabularyView: View {
    @State private var mode = 0
    @State private var query = ""
    private let data = StudyLibrary.vocabulary()

    private var words: [RussianWord] {
        let source = mode == 0 ? (data?.spelling ?? []) : (data?.stress ?? [])
        let filtered = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filtered.isEmpty else { return source }
        return source.filter { $0.word.localizedCaseInsensitiveContains(filtered) || $0.note?.localizedCaseInsensitiveContains(filtered) == true }
    }

    var body: some View {
        List {
            Section {
                Picker("Тип словаря", selection: $mode) {
                    Text("Написание").tag(0)
                    Text("Ударения").tag(1)
                }
                .pickerStyle(.segmented)
            }

            Section(header: Text(mode == 0 ? "Словарные слова" : "Орфоэпический список")) {
                ForEach(words) { word in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(word.word)
                            .font(.headline)
                            .textSelection(.enabled)
                        Text(word.category).font(.caption.weight(.medium)).foregroundStyle(.tint)
                        if let note = word.note {
                            Text(note).font(.footnote).foregroundStyle(.secondary)
                        }
                        if let source = word.source {
                            Text(source).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }

            Section(header: Text("Проверить по словарям")) {
                ForEach(FIPIStudyLinks.dictionaries) { link in
                    StudyWebLinkRow(link: link)
                        .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                        .listRowBackground(Color.clear)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(BackgroundView())
        .navigationTitle("Словарные слова")
        .searchable(text: $query, prompt: "Найти слово")
        .animation(.easeInOut(duration: 0.2), value: mode)
    }
}

// MARK: - Упражнения на вставку пропущенной буквы

struct LetterPracticeView: View {
    @ObservedObject private var store = StudyStore.shared
    let title: String
    let exercises: [LetterExercise]

    @State private var index = 0
    @State private var typed = ""
    @State private var checked = false
    @State private var score = 0

    private var current: LetterExercise? { exercises.indices.contains(index) ? exercises[index] : nil }
    private var isCorrect: Bool { typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == current?.answer.lowercased() }

    var body: some View {
        VStack(spacing: 18) {
            if index >= exercises.count {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 48)).foregroundStyle(.green)
                Text("Тренировка завершена").font(.title2.bold())
                Text("Верных ответов: \(score) из \(exercises.count)").foregroundStyle(.secondary)
                Button("Повторить") { index = 0; score = 0; typed = ""; checked = false }
                    .buttonStyle(.borderedProminent)
            } else if let task = current {
                ProgressView(value: Double(index), total: Double(max(exercises.count, 1)))
                Text("Задание \(index + 1) из \(exercises.count)").font(.footnote).foregroundStyle(.secondary)
                Text(task.pattern.replacingOccurrences(of: "_", with: "◯"))
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .padding(.vertical, 12)
                Text("Вставь пропущенную букву")
                    .font(.headline)
                TextField("Одна буква", text: $typed)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.center)
                    .font(.title2.bold())
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 150)
                    .disabled(checked)
                    .onChange(of: typed) { _, value in
                        if value.count > 1 { typed = String(value.suffix(1)) }
                    }
                if checked {
                    Label(isCorrect ? "Верно" : "Нужно повторить", systemImage: isCorrect ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(isCorrect ? .green : .orange)
                    Text(task.explain).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                        .formulaCard()
                }
                Spacer(minLength: 4)
                Button(checked ? (index == exercises.count - 1 ? "Завершить" : "Следующее задание") : "Проверить") {
                    if checked {
                        index += 1
                        typed = ""
                        checked = false
                    } else if !typed.isEmpty {
                        checked = true
                        if isCorrect { score += 1 }
                        store.record(task.id, correct: isCorrect)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!checked && typed.isEmpty)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BackgroundView())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Общие навигаторы и экзаменационные источники

struct ExamPrepView: View {
    let subject: StudySubject

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(subject.title).font(.title2.bold())
                    Text("Официальные материалы ФИПИ для подготовки. На страницах демоверсий можно выбрать документ нужного предмета.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .formulaCard()

                Text("Школьный портал").font(.headline).padding(.top, 4)
                StudyWebLinkRow(link: FIPIStudyLinks.mySchool)

                Text("Каталог заданий по экзаменам").font(.headline).padding(.top, 4)
                NavigationLink { ExamTaskCatalogView(subject: subject, kind: "ОГЭ") } label: {
                    examTile("Задания ОГЭ", "Позиции КИМ, локальные примеры и ссылки на официальный банк", icon: "doc.text.magnifyingglass", color: .blue)
                }.buttonStyle(PressScaleButtonStyle())
                NavigationLink { ExamTaskCatalogView(subject: subject, kind: "ЕГЭ") } label: {
                    examTile("Задания ЕГЭ", "Позиции КИМ, локальные примеры и ссылки на официальный банк", icon: "graduationcap.fill", color: .purple)
                }.buttonStyle(PressScaleButtonStyle())

                Text("Все предметы ОГЭ и ЕГЭ").font(.headline).padding(.top, 4)
                StudyWebLinkRow(link: StudyWebLink(title: "Предметы ОГЭ · официальный список ФИПИ", subtitle: "Русский язык, математика, физика, химия, информатика, биология, история, география, обществознание, литература, английский, немецкий, французский и испанский языки", url: "https://fipi.ru/oge/demoversii-specifikacii-kodifikatory"))
                StudyWebLinkRow(link: StudyWebLink(title: "Предметы ЕГЭ · официальный список ФИПИ", subtitle: "Открой утверждённые документы по выбранному предмету и проверь актуальную структуру КИМ", url: "https://fipi.ru/ege/demoversii-specifikacii-kodifikatory"))

                Text("Навигаторы самостоятельной подготовки").font(.headline).padding(.top, 4)
                StudyWebLinkRow(link: FIPIStudyLinks.egeNavigator)
                StudyWebLinkRow(link: FIPIStudyLinks.ogeNavigator)

                Text("Демоверсии, спецификации и кодификаторы · 2027").font(.headline).padding(.top, 4)
                StudyWebLinkRow(link: FIPIStudyLinks.egeDemos)
                StudyWebLinkRow(link: FIPIStudyLinks.ogeDemos)

                Text("Открытые банки заданий").font(.headline).padding(.top, 4)
                StudyWebLinkRow(link: FIPIStudyLinks.egeBank)
                StudyWebLinkRow(link: FIPIStudyLinks.ogeBank)
                StudyWebLinkRow(link: FIPIStudyLinks.egeVideoConsultations)

                if subject == .math {
                    Text("Каталог номеров ЕГЭ по математике").font(.headline).padding(.top, 4)
                    NavigationLink { MathTaskIndexView(level: .base) } label: {
                        examTile("Базовый уровень", "21 номер · пример, разбор и мини-тест", icon: "list.number", color: .orange)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    NavigationLink { MathTaskIndexView(level: .profile) } label: {
                        examTile("Профильный уровень", "19 номеров · пример, разбор и мини-тест", icon: "function", color: .purple)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }

                if subject == .russian {
                    Text("Справочники русского языка").font(.headline).padding(.top, 4)
                    ForEach(FIPIStudyLinks.dictionaries) { StudyWebLinkRow(link: $0) }
                }

                Text("Ссылки открываются во встроенном окне браузера приложения. Официальный банк содержит задания; локальные примеры в каталоге математики — учебные аналоги, а не копии КИМ.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.top, 6)
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("ОГЭ и ЕГЭ")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func examTile(_ title: String, _ subtitle: String, icon: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(color).frame(width: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
        .formulaCard()
    }
}

struct FIPIStudyResourcesView: View {
    var body: some View {
        List {
            Section("Школьный портал") {
                StudyWebLinkRow(link: FIPIStudyLinks.mySchool)
            }
            Section("Навигаторы") {
                StudyWebLinkRow(link: FIPIStudyLinks.egeNavigator)
                StudyWebLinkRow(link: FIPIStudyLinks.ogeNavigator)
            }
            Section("Все экзаменационные предметы") {
                StudyWebLinkRow(link: StudyWebLink(title: "Все предметы ОГЭ · ФИПИ", subtitle: "Полный список предметов и документы КИМ 2027", url: "https://fipi.ru/oge/demoversii-specifikacii-kodifikatory"))
                StudyWebLinkRow(link: StudyWebLink(title: "Все предметы ЕГЭ · ФИПИ", subtitle: "Полный список предметов и документы КИМ 2027", url: "https://fipi.ru/ege/demoversii-specifikacii-kodifikatory"))
            }
            Section("Демоверсии 2027") {
                StudyWebLinkRow(link: FIPIStudyLinks.egeDemos)
                StudyWebLinkRow(link: FIPIStudyLinks.ogeDemos)
            }
            Section("Открытые банки") {
                StudyWebLinkRow(link: FIPIStudyLinks.egeBank)
                StudyWebLinkRow(link: FIPIStudyLinks.ogeBank)
            }
        }
        .scrollContentBackground(.hidden)
        .background(BackgroundView())
        .navigationTitle("Материалы ФИПИ")
    }
}

struct TopicSourceLinksView: View {
    let subject: StudySubject

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(subject.title): официальные источники")
                    .font(.title3.bold())
                Text("На навигаторах выбери нужную тему и год подготовки. Банк ФИПИ открывается отдельно, чтобы не смешивать учебный конспект и официальные экзаменационные задания.")
                    .font(.footnote).foregroundStyle(.secondary)
                StudyWebLinkRow(link: FIPIStudyLinks.egeNavigator)
                StudyWebLinkRow(link: FIPIStudyLinks.ogeNavigator)
                StudyWebLinkRow(link: FIPIStudyLinks.egeBank)
                StudyWebLinkRow(link: FIPIStudyLinks.ogeBank)
                StudyWebLinkRow(link: FIPIStudyLinks.egeDemos)
                StudyWebLinkRow(link: FIPIStudyLinks.ogeDemos)
                if subject == .russian {
                    Text("Словари и справочники русского языка").font(.headline).padding(.top, 4)
                    ForEach(FIPIStudyLinks.dictionaries) { link in
                        StudyWebLinkRow(link: link)
                    }
                }
                if subject == .history {
                    Text("Исторические источники и материалы").font(.headline).padding(.top, 4)
                    StudyWebLinkRow(link: FIPIStudyLinks.historyRussia)
                    StudyWebLinkRow(link: FIPIStudyLinks.historyCollection)
                    StudyWebLinkRow(link: FIPIStudyLinks.historyStandard)
                }
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Источники ФИПИ")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Поэлементная подготовка к ОГЭ и ЕГЭ

private enum ExamKind: String, Identifiable {
    case oge = "ОГЭ"
    case ege = "ЕГЭ"
    var id: String { rawValue }
    var navigatorURL: String { self == .oge ? "https://fipi.ru/navigator-podgotovki/navigator-oge" : "https://fipi.ru/navigator-podgotovki/navigator-ege" }
    var demoURL: String { self == .oge ? "https://fipi.ru/oge/demoversii-specifikacii-kodifikatory" : "https://fipi.ru/ege/demoversii-specifikacii-kodifikatory" }
    func bankURL(for subject: StudySubject) -> String {
        switch (self, subject) {
        case (.oge, .russian):
            return "https://oge.fipi.ru/bank/index.php?proj=2F5EE3B12FE2A0EA40B06BF61A015416"
        case (.oge, .math):
            return "https://oge.fipi.ru/bank/index.php?proj=DE0E276E497AB3784C3FC4CC20248DC0"
        case (.oge, .physics):
            return "https://oge.fipi.ru/bank/index.php?proj=B24AFED7DE6AB5BC461219556CCA4F9B"
        case (.ege, .russian):
            return "https://ege.fipi.ru/bank/index.php?proj=F6298F3470D898D043E18BC680F60434"
        case (.ege, .math):
            return "https://ege.fipi.ru/bank/index.php?proj=AC437B34557F88EA4115D2F374B0A07B"
        case (.ege, .english):
            return "https://ege.fipi.ru/bank/index.php?proj=4B53A6CB75B0B5E1427E596EB4931A2A"
        case (.oge, _):
            return "https://oge.fipi.ru/bank/index.php?crproj=BD98FF424631BFE24D6010A4B1266CA8"
        case (.ege, _):
            return "https://ege.fipi.ru/bank/"
        }
    }
}

private struct ExamTaskVariant: Identifiable {
    let id: Int
    let prompt: String
    let solution: [String]
    let answer: String
    let quiz: String
    let options: [String]
    let correct: Int
    let explanation: String
    let diagram: String?
}

private struct ExamTaskCard: Identifiable {
    let id: String
    let number: Int
    let title: String
    let skill: String
    let example: String
    let solution: [String]
    let answer: String
    let quiz: String
    let options: [String]
    let correct: Int
    let explanation: String
    let variants: [ExamTaskVariant]
    var displayNumber: String? = nil
}

private enum ExamTaskLibrary {
    // Каталог содержит все номерные позиции КИМ-2027 по предметам приложения.
    // Условия и решения — авторские аналоги; оригинальные задания открываются в банке ФИПИ.
    static func tasks(subject: StudySubject, kind: ExamKind) -> [ExamTaskCard] {
        if subject == .math && kind == .ege {
            return MathExamTaskData.profile.map { item in
                let variants = mathProfileVariants(task: item)
                return ExamTaskCard(id: "math_ege_profile_\(item.number)", number: item.number,
                                    title: item.title, skill: "Профильная математика · пять вариантов по теме позиции",
                                    example: item.example, solution: item.steps, answer: item.answer,
                                    quiz: item.question, options: item.options, correct: item.correctIndex,
                                    explanation: item.explain, variants: variants)
            }
        }
        let authored = baseTasks(subject: subject, kind: kind) + additionalTasks(subject: subject, kind: kind)
        let count = officialPositionCount(subject: subject, kind: kind)
        let existing = Set(authored.map(\.number))
        let indexCards = (1...count).compactMap { number -> ExamTaskCard? in
            guard !existing.contains(number) else { return nil }
            return officialPositionCard(subject: subject, kind: kind, number: number)
        }
        return (authored + indexCards).sorted { $0.number < $1.number }.map { card in
            // Для авторской карточки показываем именно её условие и решение.
            // Для пустой позиции не подставляем случайную задачу другой темы.
            let generated = makeVariants(subject: subject, kind: kind, number: card.number, title: card.title)
            let variants: [ExamTaskVariant]
            if card.id.contains("_index_") {
                variants = generated
            } else {
                let first = ExamTaskVariant(id: 1, prompt: card.example, solution: card.solution,
                                            answer: card.answer, quiz: card.quiz, options: card.options,
                                            correct: card.correct, explanation: card.explanation, diagram: nil)
                let extras = generated.filter { $0.id != 1 }.map { v in
                    ExamTaskVariant(id: v.id + 1, prompt: v.prompt, solution: v.solution,
                                    answer: v.answer, quiz: v.quiz, options: v.options,
                                    correct: v.correct, explanation: v.explanation, diagram: v.diagram)
                }
                variants = [first] + Array(extras.prefix(4))
            }
            let displayNumber: String? = {
                guard subject == .english else { return nil }
                if kind == .oge && (36...38).contains(card.number) { return "Устная \(card.number - 35)" }
                if kind == .ege && (39...42).contains(card.number) { return "Устная \(card.number - 38)" }
                return nil
            }()
            let rawSkill = card.skill.replacingOccurrences(of: "Позиция №\(card.number) · ", with: "")
            let displaySkill = "5 авторских тренировочных вариантов · \(displayNumber ?? "№\(card.number)") · \(rawSkill)"
            return ExamTaskCard(id: card.id, number: card.number, title: card.title, skill: displaySkill,
                                example: card.example, solution: card.solution, answer: card.answer,
                                quiz: card.quiz, options: card.options, correct: card.correct,
                                explanation: card.explanation, variants: variants, displayNumber: displayNumber)
        }
    }

    // Число позиций взято из утверждённых структур КИМ ФИПИ 2027.
    // Для математики ЕГЭ основной каталог — профильный уровень; базовый уровень
    // остаётся отдельным тренажёром MathExamLevel.base (21 позиция).
    private static func officialPositionCount(subject: StudySubject, kind: ExamKind) -> Int {
        switch (subject, kind) {
        case (.physics, .oge): return 22
        case (.physics, .ege): return 26
        case (.russian, .oge): return 13
        case (.russian, .ege): return 27
        case (.math, .oge): return 25
        case (.math, .ege): return 19
        case (.history, .oge): return 23
        case (.history, .ege): return 22
        case (.social, .oge): return 20
        case (.social, .ege): return 25
        case (.english, .oge): return 38
        case (.english, .ege): return 42
        }
    }

    private static func officialPositionMetadata(subject: StudySubject, kind: ExamKind, number: Int) -> (title: String, format: String) {
        if subject == .physics && kind == .oge {
            switch number {
            case 1, 2: return ("Физические явления и понятия", "соответствие объектов и процессов")
            case 3: return ("Физические явления и величины", "выбор одного ответа из четырёх")
            case 4: return ("Физический текст", "заполнение пропусков словами из списка")
            case 5: return ("Физические явления и величины", "выбор одного ответа из четырёх")
            case 6...7: return ("Механические явления", "краткий числовой ответ")
            case 8: return ("Тепловые явления", "краткий числовой ответ")
            case 9...10: return ("Электромагнитные явления", "краткий числовой ответ")
            case 11: return ("Квантовые явления", "краткий числовой ответ")
            case 12...13: return ("Анализ физических процессов", "установление соответствия")
            case 14, 16: return ("Физические утверждения", "выбор двух верных утверждений из пяти")
            case 15: return ("Физический процесс", "выбор одного ответа из четырёх")
            case 17: return ("Экспериментальное задание", "практическое измерение на оборудовании")
            case 18: return ("Задание с развёрнутым ответом", "объяснение или решение")
            case 19...22: return ("Расчётная и качественная задача", "развёрнутый ответ")
            default: break
            }
        }
        if subject == .math && kind == .oge {
            let topics: [(String, String)] = [
                ("Числовые вычисления", "вычисление значения выражения"),
                ("Числовая прямая и координаты", "чтение координат и сравнение чисел"),
                ("Статистика и таблицы", "чтение таблицы, диаграммы или статистических данных"),
                ("Вероятность", "классическая вероятность случайного события"),
                ("Геометрия", "применение свойств геометрических фигур"),
                ("Алгебраические выражения", "преобразование выражения и вычисление значения"),
                ("Уравнения", "решение линейного или квадратного уравнения"),
                ("Неравенства", "решение неравенства и выбор промежутка"),
                ("Функции и графики", "чтение графика и установление свойств функции"),
                ("Текстовая задача", "составление математической модели по условию"),
                ("Практическая геометрия", "периметр, площадь и объём"),
                ("Преобразование формул", "выражение переменной из формулы"),
                ("Степени и корни", "применение свойств степеней и квадратных корней"),
                ("Последовательности", "арифметическая или геометрическая закономерность"),
                ("Тригонометрия", "значения тригонометрических выражений"),
                ("Геометрические вычисления", "углы, подобие и теорема Пифагора"),
                ("Алгебраическая задача", "многошаговое преобразование выражения"),
                ("Система уравнений", "решение системы и интерпретация результата"),
                ("Практическая задача", "выбор модели и проверка единиц измерения"),
                ("Графическая задача", "анализ графика зависимости"),
                ("Геометрическое доказательство", "обоснование вывода с опорой на свойства фигур"),
                ("Геометрическая задача", "последовательное применение теорем"),
                ("Алгебраическая задача", "комбинация нескольких математических действий"),
                ("Текстовая задача повышенной сложности", "составление и решение модели"),
                ("Задача с развёрнутым решением", "обоснование всех этапов вычисления")
            ]
            let item = topics[number - 1]
            return (item.0, item.1)
        }
        if subject == .physics && kind == .ege {
            let topics: [(String, String)] = [
                ("Кинематика", "анализ графика или закона движения"),
                ("Динамика", "законы Ньютона и силы"),
                ("Законы сохранения", "импульс и энергия"),
                ("Механические колебания и волны", "период, частота и характеристики волны"),
                ("Молекулярная физика", "уравнение состояния и свойства газа"),
                ("Термодинамика", "количество теплоты и первый закон термодинамики"),
                ("Электростатика", "электрическое поле и взаимодействие зарядов"),
                ("Постоянный ток", "закон Ома и электрическая цепь"),
                ("Магнитное поле", "действие магнитного поля на ток и заряд"),
                ("Электромагнитная индукция", "изменение магнитного потока"),
                ("Оптика", "геометрическая оптика и построение изображения"),
                ("Квантовая физика", "фотоэффект и энергия кванта"),
                ("Анализ физических процессов", "выбор закономерности и объяснение результата"),
                ("Графики и таблицы", "извлечение данных и анализ зависимости"),
                ("Эксперимент", "обработка результатов измерений и оценка погрешности"),
                ("Механика", "расчётная задача с несколькими этапами"),
                ("Молекулярная физика и термодинамика", "расчёт с использованием физических законов"),
                ("Электродинамика", "расчёт электрической цепи или поля"),
                ("Колебания и волны", "связь периода, частоты и энергии"),
                ("Оптика", "расчёт и анализ оптической системы"),
                ("Квантовые явления", "энергия фотона и строение атома"),
                ("Механика · развёрнутый ответ", "обоснование решения с формулами и единицами"),
                ("Термодинамика · развёрнутый ответ", "последовательное применение законов"),
                ("Электродинамика · развёрнутый ответ", "расчёт с объяснением физических закономерностей"),
                ("Смешанная физическая задача", "комбинация нескольких разделов физики"),
                ("Экспериментальные данные", "анализ модели, графика и результата измерений")
            ]
            let item = topics[number - 1]
            return (item.0, item.1)
        }
        if subject == .russian && kind == .ege {
            let topics: [(String, String)] = [
                ("Информационная обработка текста", "поиск и понимание информации в тексте"),
                ("Средства связи предложений", "определение языкового средства связи"),
                ("Стили и функциональные особенности речи", "распознавание стиля и типа речи"),
                ("Орфоэпические нормы", "постановка нормативного ударения"),
                ("Паронимы", "выбор паронима с учётом значения"),
                ("Лексические нормы", "устранение речевой ошибки"),
                ("Грамматические нормы", "исправление грамматической ошибки"),
                ("Синтаксические нормы", "построение грамматически правильного предложения"),
                ("Правописание корней", "выбор написания корня слова"),
                ("Правописание приставок", "орфографический анализ приставки"),
                ("Правописание суффиксов", "выбор нормативного написания суффикса"),
                ("Личные формы глаголов и причастия", "выбор суффикса и формы слова"),
                ("НЕ и НИ", "слитное и раздельное написание"),
                ("Н и НН", "правописание одной и двух букв Н"),
                ("Слитное, дефисное и раздельное написание", "орфографический выбор"),
                ("Пунктуация при однородных членах", "расстановка знаков препинания"),
                ("Обособленные члены предложения", "пунктуационный анализ"),
                ("Вводные конструкции и обращения", "разграничение вводных слов и членов предложения"),
                ("Сложноподчинённые предложения", "границы частей и знаки препинания"),
                ("Сложные предложения", "пунктуация на стыке союзов и частей"),
                ("Пунктуационный анализ текста", "объяснение постановки знаков препинания"),
                ("Смысловая связь предложений", "анализ логики и связи фрагментов текста"),
                ("Функционально-смысловые типы речи", "анализ содержания и композиции"),
                ("Лексическое значение и выразительность", "понимание языковых средств"),
                ("Средства выразительности", "распознавание тропов и фигур речи"),
                ("Комплексный анализ текста", "анализ языковых и смысловых особенностей"),
                ("Сочинение по прочитанному тексту", "проблема, позиция автора, комментарий, аргументация и вывод")
            ]
            let item = topics[number - 1]
            return (item.0, item.1)
        }
        if subject == .math && kind == .ege {
            let titles = [
                1: "Планиметрия", 2: "Векторы", 3: "Стереометрия", 4: "Классическая вероятность",
                5: "Вероятности сложных событий", 6: "Уравнения", 7: "Вычисления и преобразования",
                8: "Производная и первообразная", 9: "Прикладная задача", 10: "Текстовая задача",
                11: "Графики функций", 12: "Наибольшее и наименьшее значения функции",
                13: "Уравнение", 14: "Стереометрия: доказательство и вычисления",
                15: "Неравенство", 16: "Экономическая задача", 17: "Планиметрия: доказательство",
                18: "Задача с параметром", 19: "Числа и их свойства"
            ]
            return (titles[number] ?? "Позиция №\(number) · профильная математика", "формат по спецификации ЕГЭ-2027")
        }
        if subject == .history && kind == .ege {
            if number == 15 { return ("Работа с историческим источником", "источник по всеобщей истории · отдельная позиция КИМ-2027") }
            if number == 20 { return ("Исторические понятия", "понимание и корректное использование исторических понятий") }
            if number == 22 { return ("Аргументы по истории России", "развёрнутый ответ: два исторических аргумента") }
            let titles = ["Хронология российской истории", "Исторические понятия и термины", "Причинно-следственные связи", "Историческая карта", "Исторические личности", "Культура России", "Внешняя политика России", "Внутренняя политика", "Реформы и преобразования", "Исторические источники", "События и процессы", "История зарубежных стран", "Сравнение исторических явлений", "Работа с иллюстративным материалом", "Исторический источник · всеобщая история", "Историческая последовательность", "Аргументация исторической оценки", "Культурно-исторические процессы", "Анализ исторической ситуации", "Исторические понятия", "Развёрнутая аргументация", "Аргументы по истории России"]
            return (titles[number - 1], "проверка исторических знаний и умений; конкретный формат ответа сверяется со спецификацией")
        }
        if subject == .social && kind == .oge {
            if number == 17 {
                return ("Анализ социальной информации: выводы и аргументы", "развёрнутый ответ: сформулировать выводы и подкрепить их аргументами")
            }
            if (18...20).contains(number) {
                return ("Анализ текста социальной направленности", "развёрнутый ответ по текстовому источнику; три позиции в структуре КИМ-2027")
            }
            return ("Обществознание · позиция №\(number)", "краткий ответ; в КИМ-2027 изменён порядок ряда заданий, поэтому точный формат этой позиции сверяется с демоверсией")
        }
        if subject == .social && kind == .ege {
            return number <= 16
                ? ("Обществознание · позиция №\(number)", "задание части 1 · краткий ответ")
                : ("Обществознание · развёрнутый ответ №\(number)", "задание части 2 · самостоятельная формулировка ответа")
        }
        if subject == .russian && kind == .oge && number == 13 {
            return ("Сочинение-рассуждение", "один из форматов 13.1, 13.2 или 13.3 по тексту")
        }
        if subject == .russian && kind == .ege && number == 27 {
            return ("Сочинение по прочитанному тексту", "развёрнутый ответ · проблема, позиция автора, комментарий и собственная позиция")
        }
        if subject == .history && kind == .oge {
            let titles = ["Древняя Русь", "Русские земли и княжества", "Образование единого государства", "Россия в XVI веке", "Смутное время", "Россия в XVII веке", "Преобразования Петра I", "Россия в XVIII веке", "Внутренняя политика XIX века", "Внешняя политика XIX века", "Общественные движения", "Реформы и контрреформы", "Россия в начале XX века", "Революции 1917 года", "Гражданская война", "СССР в 1920–1930-е годы", "Великая Отечественная война", "Послевоенное развитие", "Вторая половина XX века", "Современная Россия"]
            if number >= 21 {
                return ("Исторический материал · позиция №\(number)", "позиция КИМ-2027 после исключения прежнего задания №21; сверить точный формат по демоверсии")
            }
            return (titles[number - 1], "исторический факт, дата, понятие, источник или связь событий")
        }
        if subject == .english {
            if kind == .oge {
                switch number {
                case 1...11: return ("Аудирование · №\(number)", "понимание основного содержания, деталей и запрашиваемой информации на слух")
                case 12...19: return ("Чтение · №\(number)", "понимание основного содержания и деталей письменного текста")
                case 20...28: return ("Грамматика · №\(number)", "выбор правильной грамматической формы")
                case 29...34: return ("Словообразование · №\(number)", "образование однокоренного слова нужной части речи")
                case 35: return ("Электронное письмо", "письменный ответ объёмом 100–120 слов по трём пунктам")
                case 36: return ("Устная часть · чтение вслух", "чтение короткого текста с правильным произношением и паузами")
                case 37: return ("Устная часть · диалог-расспрос", "ответы на вопросы собеседника")
                default: return ("Устная часть · тематический монолог", "связное высказывание по плану")
                }
            }
            switch number {
            case 1...9: return ("Аудирование · №\(number)", "понимание общего содержания, деталей и позиции говорящего")
            case 10...18: return ("Чтение · №\(number)", "поиск информации, понимание содержания и логических связей")
            case 19...29: return ("Грамматика · №\(number)", "грамматические формы и структуры в контексте")
            case 30...36: return ("Лексика · №\(number)", "выбор лексической единицы с учётом контекста")
            case 37: return ("Электронное письмо", "личное электронное письмо объёмом 100–140 слов")
            case 38: return ("Развёрнутое высказывание по таблице или диаграмме", "сравнение данных, проблема, решение и собственное мнение")
            case 39: return ("Устная часть · чтение вслух", "выразительное чтение текста")
            case 40: return ("Устная часть · вопросы по объявлению", "ответы на вопросы по предложенной ситуации")
            case 41: return ("Устная часть · интервью", "ответы на вопросы в формате интервью")
            default: return ("Устная часть · тематический монолог", "связное высказывание по плану")
            }
        }
        if subject == .social && kind == .ege {
            let names = ["Человек и общество", "Экономика: спрос и предложение", "Экономика: финансовые институты", "Социальные отношения", "Политика и власть", "Право и законодательство", "Экономические системы", "Социальная структура", "Политический процесс", "Конституционное право", "Финансовая грамотность", "Налоги и бюджет", "Рынок труда", "Социальные нормы", "Государство и гражданское общество", "Анализ графика или таблицы", "Анализ социальной информации", "Примеры и пояснения", "Составление плана", "Обоснование позиции", "Анализ текста", "Развёрнутый ответ по тексту", "Сложный план и аргументация", "Правовое решение ситуации", "Развёрнутый ответ по обществознанию"]
            return (names[number - 1], number <= 16 ? "задание с кратким ответом: анализ понятия, признака или данных" : "задание с развёрнутым ответом: структура ответа зависит от формулировки КИМ")
        }
        if subject == .physics && kind == .oge {
            return ("\(titleForPhysicsOGE(number))", "\(metadataFormatForPhysicsOGE(number))")
        }
        return ("Позиция №\(number) · \(subject.rawValue)", "сверь точный тип ответа и критерии с утверждённой спецификацией ФИПИ-2027")
    }

    private static func titleForPhysicsOGE(_ number: Int) -> String {
        switch number {
        case 1...5: return "Физические явления, величины и текст"
        case 6...7: return "Механические явления и расчёты"
        case 8: return "Тепловые явления"
        case 9...10: return "Электромагнитные явления"
        case 11: return "Квантовые явления"
        case 12...13: return "Анализ физических процессов"
        case 14...16: return "Физические утверждения и закономерности"
        case 17: return "Экспериментальное задание"
        case 18...22: return "Расчётная или качественная задача"
        default: return "Физика"
        }
    }

    private static func metadataFormatForPhysicsOGE(_ number: Int) -> String {
        switch number {
        case 1...5: return "выбор ответа, работа с физическим текстом и понятиями"
        case 6...11: return "краткий числовой ответ по физической формуле"
        case 12...13: return "анализ процесса и установление соответствия"
        case 14, 16: return "выбор двух верных утверждений"
        case 15: return "выбор одного ответа"
        case 17: return "практическое измерение и обработка результата"
        default: return "решение или объяснение с развёрнутым ответом"
        }
    }

    private static func officialPositionCard(subject: StudySubject, kind: ExamKind, number: Int) -> ExamTaskCard {
        let examName = kind.rawValue
        let levelNote = subject == .math && kind == .ege ? "Профильный уровень. Базовый уровень: отдельный каталог из 21 задания." : ""
        let metadata = officialPositionMetadata(subject: subject, kind: kind, number: number)
        let title = metadata.title
        let skill = "Позиция №\(number) · \(metadata.format)"
        let example = "Полное проверенное условие именно этой позиции КИМ пока не встроено в локальную базу. Номер позиции в экзаменационном варианте не всегда совпадает с внутренним номером карточки открытого банка. Найди в банке задание по предмету и проверяемому умению из спецификации, затем сверь тип ответа и критерии. Мы не подменяем условие случайной задачей. \(levelNote)"
        let solution = [
            "Сначала сверь номер и формат задания со спецификацией ФИПИ 2027 года.",
            "Открой официальный банк заданий, выбери предмет и найди модель задания по теме и проверяемому умению из спецификации. Не ориентируйся только на порядковый номер карточки банка.",
            "После выполнения проверь ответ и критерии оценивания в официальных материалах."
        ]
        let quiz = "Где проверять актуальную формулировку и формат позиции №\(number) для \(examName)-2027?"
        let options = ["В открытом банке ФИПИ и спецификации 2027 года", "В случайном старом варианте без указания года", "По номеру карточки в приложении без сверки"]
        return task("\(subject.rawValue)_\(kind.rawValue)_index_\(number)", number, title, skill, example, solution, "Зависит от конкретного варианта", quiz, options, 0, "Нумерацию и содержание нужно сверять с утверждённой спецификацией 2027 года. Локальная карточка помогает перейти к официальному источнику, но не подменяет само задание КИМ.")
    }

    private static func baseTasks(subject: StudySubject, kind: ExamKind) -> [ExamTaskCard] {
        switch (subject, kind) {
        case (.math, .oge): return [
            task("moge1",1,"Вычисления с числами","Действия с рациональными числами","Вычислите: 2,4 · 5 − 3,6.",["Сначала выполняем умножение: 2,4 · 5 = 12.","Затем вычитание: 12 − 3,6 = 8,4."],"8,4","Чему равно 1,2 · 4 + 0,5?",["4,8","5,3","5,8","6,2"],1,"Сначала умножение, затем сложение: 4,8 + 0,5 = 5,3."),
            task("moge2",2,"Практическая задача","Чтение таблицы и вычисление стоимости","Тетрадь стоит 48 рублей. Сколько стоят 5 таких тетрадей?",["Цена одной тетради — 48 рублей.","Умножаем цену на количество: 48 · 5 = 240."],"240 рублей","Один билет стоит 350 рублей. Сколько стоят 3 билета?",["700","950","1050","1150"],2,"Стоимость нескольких одинаковых билетов равна цене одного билета, умноженной на количество: 350 · 3 = 1050."),
            task("moge3",3,"Дроби и десятичные числа","Арифметические действия с дробями","Вычислите: 3/4 + 1/2.",["Приведём дроби к общему знаменателю: 1/2 = 2/4.","Складываем: 3/4 + 2/4 = 5/4 = 1,25."],"1,25","Чему равно 2/5 + 1/10?",["0,4","0,5","0,6","0,7"],1,"2/5 = 4/10; 4/10 + 1/10 = 5/10 = 0,5."),
            task("moge4",4,"Линейное уравнение","Решение уравнения с одной переменной","Решите уравнение: 3x − 7 = 11.",["Перенесём −7 в правую часть: 3x = 11 + 7.","3x = 18, поэтому x = 6."],"6","Решите уравнение: 5x + 4 = 29.",["4","5","6","7"],1,"5x = 29 − 4 = 25; x = 25/5 = 5."),]
        case (.math, .ege): return [
            task("mege1",1,"Планиметрия","Площадь прямоугольника","Стороны прямоугольника равны 7 см и 4 см. Найдите площадь.",["Площадь прямоугольника равна произведению его сторон.","S = 7 · 4 = 28 см²."],"28 см²","Стороны прямоугольника 9 см и 6 см. Найдите площадь.",["15 см²","30 см²","54 см²","60 см²"],2,"Площадь равна произведению длины и ширины: 9 · 6 = 54 см²."),
            task("mege2",2,"Вероятность","Классическая вероятность","В коробке 3 красных и 2 синих шара. Какова вероятность достать красный шар?",["Всего шаров: 3 + 2 = 5.","Благоприятных исходов 3, поэтому P = 3/5."],"0,6","В мешке 4 белых и 6 чёрных жетонов. Найдите вероятность выбрать белый.",["0,4","0,6","0,25","0,75"],0,"Всего 10 жетонов, белых 4. Вероятность 4/10 = 0,4."),
            task("mege3",3,"Логарифмы","Определение логарифма","Вычислите: log₂ 8.",["Логарифм показывает, в какую степень нужно возвести основание.","Так как 2³ = 8, то log₂ 8 = 3."],"3","Чему равно log₃ 27?",["2","3","4","9"],1,"3³ = 27, следовательно log₃ 27 = 3."),
            task("mege4",4,"Производная","Нахождение значения производной","Найдите f′(2), если f(x) = x² − 3x.",["Производная: f′(x) = 2x − 3.","Подставляем x = 2: f′(2) = 4 − 3 = 1."],"1","Найдите f′(3), если f(x) = x² + 2x.",["6","7","8","9"],2,"f′(x) = 2x + 2; f′(3) = 6 + 2 = 8."),]
        case (.physics, .oge): return [
            task("poge1",1,"Механическое движение","Скорость, путь и время","Автомобиль проехал 120 км за 2 часа. Найдите среднюю скорость.",["Используем формулу v = s/t.","Подставляем: v = 120/2 = 60 км/ч."],"60 км/ч","Путь 150 км пройден за 3 часа. Чему равна скорость?",["30 км/ч","45 км/ч","50 км/ч","60 км/ч"],2,"Средняя скорость равна пути, делённому на время: 150/3 = 50 км/ч."),
            task("poge2",2,"Плотность вещества","Масса и объём","Масса тела 600 г, объём 200 см³. Найдите плотность.",["Формула плотности: ρ = m/V.","ρ = 600/200 = 3 г/см³."],"3 г/см³","Масса 500 г, объём 100 см³. Плотность равна…",["2 г/см³","5 г/см³","10 г/см³","50 г/см³"],1,"Плотность — масса, делённая на объём: 500/100 = 5 г/см³."),
            task("poge3",3,"Электрический ток","Закон Ома для участка цепи","Напряжение на резисторе 12 В, сопротивление 4 Ом. Найдите силу тока.",["Закон Ома: I = U/R.","I = 12/4 = 3 А."],"3 А","Напряжение 10 В, сопротивление 5 Ом. Чему равен ток?",["1 А","2 А","5 А","50 А"],1,"По закону Ома I = 10/5 = 2 А."),
            task("poge4",4,"Кинетическая энергия","Расчёт энергии движения","Масса тела 2 кг, скорость 3 м/с. Найдите кинетическую энергию.",["Используем Eₖ = mv²/2.","Eₖ = 2 · 3² / 2 = 9 Дж."],"9 Дж","Масса 4 кг, скорость 2 м/с. Найдите кинетическую энергию.",["4 Дж","8 Дж","16 Дж","32 Дж"],1,"Eₖ = 4 · 2² / 2 = 8 Дж."),]
        case (.physics, .ege): return [
            task("pege1",1,"Кинематика","Равноускоренное движение","Тело начинает движение из состояния покоя с ускорением 2 м/с². Найдите скорость через 5 с.",["Для равноускоренного движения v = v₀ + at.","v₀ = 0, a = 2 м/с², t = 5 с.","v = 0 + 2 · 5 = 10 м/с."],"10 м/с","Тело стартует из покоя с ускорением 3 м/с². Скорость через 4 с?",["7 м/с","12 м/с","14 м/с","24 м/с"],1,"v = at = 3 · 4 = 12 м/с."),
            task("pege2",2,"Динамика","Второй закон Ньютона","На тело массой 4 кг действует равнодействующая сила 12 Н. Найдите ускорение.",["Второй закон Ньютона: F = ma.","Выражаем ускорение: a = F/m.","a = 12/4 = 3 м/с²."],"3 м/с²","Сила 20 Н действует на тело массой 5 кг. Найдите ускорение.",["2 м/с²","4 м/с²","5 м/с²","100 м/с²"],1,"a = F/m = 20/5 = 4 м/с²."),
            task("pege3",3,"Работа силы","Работа постоянной силы","Сила 10 Н перемещает тело на 3 м по направлению силы. Найдите работу.",["При совпадении направления силы и перемещения A = Fs.","A = 10 · 3 = 30 Дж."],"30 Дж","Сила 8 Н перемещает тело на 5 м по направлению силы. Работа равна…",["13 Дж","20 Дж","40 Дж","80 Дж"],2,"A = Fs = 8 · 5 = 40 Дж."),
            task("pege4",4,"Электрическая мощность","Связь мощности, напряжения и тока","При напряжении 12 В сила тока равна 2 А. Найдите мощность.",["Используем формулу P = UI.","P = 12 · 2 = 24 Вт."],"24 Вт","Напряжение 10 В, ток 3 А. Найдите мощность.",["13 Вт","20 Вт","30 Вт","40 Вт"],2,"P = UI = 10 · 3 = 30 Вт."),]
        case (.russian, .oge): return [
            task("roge1",1,"Понимание текста","Определение основной мысли","Прочитай небольшой текст и сформулируй, какую главную мысль должен передать автор.",["Определи тему: о чём говорится в тексте.","Найди мысль, которая объединяет все примеры и детали.","Не подменяй основную мысль отдельной подробностью."],"Главная мысль формулируется одним законченным предложением.","Что помогает определить основную мысль текста?",["Только первое слово","Общая мысль, объединяющая содержание","Количество абзацев","Самое длинное предложение"],1,"Основная мысль выражает то, ради чего автор создал текст; её нужно подтверждать всем содержанием."),
            task("roge2",2,"Средства выразительности","Распознавание эпитета","Определи средство выразительности в сочетании «золотая осень».",["Эпитет — образное определение, подчёркивающее признак.","Слово «золотая» передаёт не материал, а цвет и красоту осени."],"Эпитет","Какое средство выразительности использовано в выражении «лес задумался»?",["Олицетворение","Гипербола","Сравнение","Антитеза"],0,"Неживому объекту приписано действие человека — это олицетворение."),
            task("roge3",3,"Орфография","Правописание производных предлогов","Выберите правильное написание: «Мы вернёмся ___ недели».",["В значении времени используется производный предлог «в течение».","На конце предлога пишется Е: в течение недели."],"в течение недели","Выберите правильный вариант.",["В течении часа","В течение часа","Втечение часа","Втечении часа"],1,"Производный предлог «в течение» пишется раздельно и оканчивается на Е."),
            task("roge4",4,"Синтаксис","Однородные члены предложения","Найдите предложение с однородными членами: «На столе лежали книги, тетради и карандаши».",["Книги, тетради и карандаши отвечают на один вопрос и относятся к одному сказуемому.","Это однородные подлежащие? Здесь они являются однородными дополнениями при сказуемом «лежали»? Нет: это однородные подлежащие, выраженные существительными."],"Книги, тетради и карандаши","Какие слова являются однородными в предложении «В саду росли яблони, груши и сливы»?",["В саду","Росли","Яблони, груши и сливы","В саду росли"],2,"Яблони, груши и сливы — однородные подлежащие, соединённые перечислительной интонацией."),]
        case (.russian, .ege): return [
            task("rege1",1,"Средства связи предложений","Лексический повтор и местоименная связь","В двух соседних предложениях найди слово или местоимение, которое связывает их по смыслу.",["Сопоставь ключевые слова соседних предложений.","Проверь, заменяет ли местоимение ранее названное существительное.","Убедись, что связь относится именно к указанным предложениям."],"Зависит от предложенного текста.","Какое средство связи использовано: «На столе лежала книга. Она была раскрыта»?",["Антоним","Местоименная связь","Вводное слово","Союз между частями сложного предложения"],1,"Местоимение «она» заменяет существительное «книга» из предыдущего предложения."),
            task("rege2",2,"Лексические нормы","Точность словоупотребления","Выбери нормативное сочетание: «оказать помощь» или «произвести помощь».",["Проверь устойчивую сочетаемость глагола и существительного.","Нормативный вариант — «оказать помощь»."],"Оказать помощь","Выбери нормативное сочетание.",["Одеть пальто","Надеть пальто","Оплатить за проезд","Уверенность в победу"],1,"Правильно: надеть пальто; оплатить проезд; уверенность в победе."),
            task("rege3",3,"Н и НН в суффиксах","Правописание прилагательных","Выберите слово, в котором пишется одна буква Н.",["В прилагательном «кожаный» пишется одна Н.","Слова «стеклянный», «деревянный», «оловянный» — исключения с НН."],"кожаный","В каком слове пишется одна Н?",["деревянный","оловянный","кожаный","стеклянный"],2,"Кожаный — одна Н; деревянный, оловянный и стеклянный — исключения с НН."),
            task("rege4",4,"Пунктуация","Запятая в сложноподчинённом предложении","Выберите предложение с правильно поставленной запятой.",["Придаточная часть с союзом «что» отделяется от главной запятой.","Правильно: «Я знаю, что ты придёшь»."],"Я знаю, что ты придёшь.","В каком варианте запятая поставлена верно?",["Я уверен что, всё получится.","Я уверен, что всё получится.","Я, уверен что всё получится.","Я уверен что всё, получится."],1,"Запятая ставится на границе главной и придаточной частей перед союзом «что»."),]
        case (.history, .oge): return [
            task("hoge1",1,"Хронология","Расположение событий по времени","Расположи события: Крещение Руси; призвание варягов; Ледовое побоище.",["Призвание варягов традиционно датируется 862 годом.","Крещение Руси произошло в 988 году.","Ледовое побоище состоялось в 1242 году."],"862 → 988 → 1242","Какое событие произошло раньше?",["Крещение Руси","Ледовое побоище","Призвание варягов","Куликовская битва"],2,"Призвание варягов относится к IX веку и предшествует остальным перечисленным событиям."),
            task("hoge2",2,"Исторические источники","Работа с письменным источником","При анализе отрывка летописи определи эпоху, автора (если известен) и описываемое событие.",["Выдели имена, географические названия и даты.","Сопоставь детали с изученными событиями.","Не делай вывод только по одному незнакомому слову."],"Ответ подтверждается признаками текста.","Что является письменным историческим источником?",["Берестяная грамота","Курган","Монета без надписи","Остатки жилища"],0,"Берестяная грамота содержит письменный текст и относится к письменным источникам."),
            task("hoge3",3,"Важнейшие даты","Отечественная история XIV века","В каком году произошла Куликовская битва?",["Куликовская битва состоялась в 1380 году.","Её связывают с борьбой русских княжеств против ордынского владычества."],"1380 год","В каком году произошло Ледовое побоище?",["1223","1237","1240","1242"],3,"Ледовое побоище произошло в 1242 году."),
            task("hoge4",4,"Правители России","Реформы второй половины XIX века","При каком императоре в России было отменено крепостное право?",["Манифест об отмене крепостного права был издан Александром II.","Это событие произошло в 1861 году."],"Александр II","Кто подписал манифест об отмене крепостного права?",["Александр I","Николай I","Александр II","Александр III"],2,"Крепостное право отменил Александр II в 1861 году."),]
        case (.history, .ege): return [
            task("hege1",1,"Историческая хронология","Соотнесение событий и дат","Укажи век события, произошедшего в 1612 году.",["Для определения века раздели год на сотни.","Годы 1601–1700 относятся к XVII веку."],"XVII век","К какому веку относится 1812 год?",["XVII","XVIII","XIX","XX"],2,"1812 год входит в промежуток 1801–1900 годов — это XIX век."),
            task("hege2",2,"Исторические личности","Связь личности и события","Назови российского императора, при котором началась Отечественная война 1812 года.",["Событие относится к периоду правления Александра I.","Сверь имя правителя с хронологическими рамками."],"Александр I","Кто был российским императором в 1812 году?",["Пётр I","Александр I","Николай I","Александр II"],1,"В 1812 году российским императором был Александр I."),
            task("hege3",3,"Историческая последовательность","События XIX — начала XX века","Расположите события по времени: отмена крепостного права; восстание декабристов; первая российская революция.",["Восстание декабристов произошло в 1825 году.","Крепостное право отменили в 1861 году.","Первая российская революция началась в 1905 году."],"1825 → 1861 → 1905","Какое событие произошло раньше остальных?",["Отмена крепостного права","Первая российская революция","Восстание декабристов","Февральская революция"],2,"Восстание декабристов произошло в 1825 году, раньше событий 1861 и 1905 годов."),
            task("hege4",4,"Реформы и исторические личности","Связь реформы и правителя","С каким императором связана отмена крепостного права в 1861 году?",["Реформу провёл Александр II.","Её начало связано с Манифестом 19 февраля 1861 года по старому стилю."],"Александр II","Кто правил Россией во время отмены крепостного права?",["Николай I","Александр II","Александр III","Николай II"],1,"В 1861 году императором был Александр II."),]
        case (.social, .oge): return [
            task("soge1",1,"Человек и общество","Сферы общественной жизни","Определи, к какой сфере относится деятельность школы по обучению учеников.",["Обучение связано с передачей знаний и социализацией.","Это относится к духовной сфере общественной жизни."],"Духовная сфера","К какой сфере относится производство автомобилей?",["Экономическая","Политическая","Духовная","Социальная"],0,"Производство товаров относится к экономической сфере."),
            task("soge2",2,"Экономика","Факторы производства","Назови фактор производства, который включает оборудование и здания.",["Оборудование и здания используются для создания товаров и услуг.","В экономике их относят к капиталу."],"Капитал","Какой фактор производства обозначает труд работников?",["Земля","Труд","Капитал","Предпринимательство"],1,"Труд — деятельность людей по производству товаров и оказанию услуг."),
            task("soge3",3,"Право и обязанности","Правоспособность и дееспособность","С какого возраста по общему правилу наступает полная гражданская дееспособность в России?",["По общему правилу полная гражданская дееспособность наступает с 18 лет.","Закон предусматривает отдельные исключения, например вступление в брак до 18 лет в установленном порядке."],"С 18 лет","Какой возраст является общим возрастом полной гражданской дееспособности?",["14 лет","16 лет","18 лет","21 год"],2,"Общее правило — полная гражданская дееспособность с 18 лет."),
            task("soge4",4,"Экономика семьи","Доходы и расходы","Семья получила за месяц 70 000 рублей и потратила 54 000 рублей. Каков остаток средств?",["Вычитаем расходы из доходов: 70 000 − 54 000.","Остаток составляет 16 000 рублей."],"16 000 рублей","Доход семьи — 62 000 рублей, расходы — 49 000 рублей. Остаток равен…",["11 000","13 000","15 000","17 000"],1,"62 000 − 49 000 = 13 000 рублей."),]
        case (.social, .ege): return [
            task("sege1",1,"Человек и общество","Познание и истина","Объясни различие между абсолютной и относительной истиной.",["Абсолютная истина — полное и неизменное знание о предмете.","Относительная истина — знание неполное и уточняемое по мере развития науки."],"Абсолютная истина полна; относительная уточняется.","Какое знание называют относительной истиной?",["Полное и окончательное","Неполное, исторически развивающееся","Заведомо ложное","Не связанное с действительностью"],1,"Относительная истина отражает объект верно, но не исчерпывает его полностью."),
            task("sege2",2,"Экономика","Спрос и предложение","Объясни, что обычно происходит со спросом на товар при снижении его цены при прочих равных условиях.",["По закону спроса при прочих равных условиях снижение цены обычно увеличивает величину спроса.","Важно учитывать оговорку «при прочих равных условиях»."],"Величина спроса обычно увеличивается.","Что показывает закон спроса?",["При росте цены величина спроса обычно растёт","При снижении цены величина спроса обычно растёт","Цена не влияет на спрос","Спрос всегда равен предложению"],1,"Закон спроса описывает обратную зависимость между ценой и величиной спроса при прочих равных условиях."),
            task("sege3",3,"Политическая система","Признаки демократического режима","Какой признак характерен для демократического политического режима?",["Для демократии характерны политический плюрализм, выборность органов власти и гарантии прав и свобод.","Единственная обязательная идеология и запрет оппозиции не являются признаками демократии."],"Политический плюрализм и свободные выборы","Что характерно для демократического режима?",["Запрет политической конкуренции","Свободные выборы и политический плюрализм","Отсутствие прав и свобод","Неограниченная власть одного лица"],1,"Демократия предполагает политическую конкуренцию, участие граждан и гарантии прав."),
            task("sege4",4,"Конституционное право","Основы конституционного строя РФ","Как согласно Конституции РФ определяется Россия по форме государственного устройства?",["Российская Федерация является федеративным государством.","Это означает наличие субъектов Федерации и разграничение предметов ведения."],"Федеративное государство","Как называется форма государственного устройства России?",["Унитарное государство","Конфедерация","Федерация","Монархия"],2,"Россия — федеративное государство; монархия и республика относятся к форме правления."),]
        case (.english, .oge): return [
            task("engoge1",1,"Reading","Understanding the main idea","Read a short text and choose the sentence that best describes its main idea.",["Read the whole text first.","Find the repeated topic and the author's main message.","Avoid choosing an answer that mentions only one small detail."],"The answer depends on the text.","Which strategy is best for finding the main idea?",["Read only the title","Look for the central message of the whole text","Choose the longest option","Ignore the final paragraph"],1,"The main idea summarizes the whole text, not just one detail."),
            task("engoge2",2,"Grammar","Present Simple","Complete: She ___ to school every day.",["The subject is third-person singular: she.","In Present Simple, add -s to most verbs after he/she/it."],"goes","Choose the correct form: He ___ football on Sundays.",["play","plays","playing","played"],1,"With he/she/it in Present Simple, the verb usually takes -s: plays."),
            task("engoge3",3,"Past Simple","Глаголы в прошедшем времени","Complete the sentence: Yesterday we ___ to the park.",["The word «yesterday» shows that we need Past Simple.","The past form of «go» is «went»."],"went","Choose the correct form: Last weekend she ___ her grandmother.",["visit","visits","visited","visiting"],2,"«Last weekend» refers to the past; the Past Simple form is «visited»."),
            task("engoge4",4,"Comparatives","Сравнительная степень прилагательных","Complete: This book is ___ than that one.",["For a longer adjective such as «interesting», use «more».","The correct phrase is «more interesting than»."],"more interesting","Choose the correct comparative form: My bag is ___ than yours.",["heavy","heavier","the heaviest","more heavy"],1,"For short adjectives ending in consonant + y, change y to i and add -er: heavier."),]
        case (.english, .ege): return [
            task("enge1",1,"Listening","Understanding key information","Listen for names, numbers, places and the speaker's main intention.",["Read the answer options before listening.","Listen once for the general idea.","Listen again for the detail that distinguishes the options."],"Depends on the recording.","What should you do before listening?",["Read the answer options","Translate every word","Choose randomly","Ignore the task"],0,"Reading the options prepares you to listen for relevant information."),
            task("enge2",2,"Grammar and vocabulary","Word formation","Choose the correct form of the word in brackets to complete the sentence.",["Identify the part of speech required by the sentence.","Check whether a prefix or suffix is needed.","Read the completed sentence to verify meaning and grammar."],"Depends on the sentence.","Which suffix commonly forms an adjective from care?",["-ful","-ness","-ly","-ment"],0,"Careful is an adjective formed with the suffix -ful."),
            task("enge3",3,"Reported Speech","Согласование времён в косвенной речи","Complete: He said that he ___ tired.",["The reporting verb «said» is in the past.","In standard backshift, «am» changes to «was»."],"was","Choose the correct option: Anna said she ___ the answer.",["know","knows","knew","knowing"],2,"After «said» in the past, Present Simple usually shifts to Past Simple: knew."),
            task("enge4",4,"Conditionals","Первый тип условных предложений","Complete: If it rains tomorrow, we ___ at home.",["This is a real future possibility: First Conditional.","Use Present Simple after «if» and «will» in the main clause."],"will stay","Choose the correct ending: If I have time, I ___ you.",["called","will call","would called","call yesterday"],1,"First Conditional: If + Present Simple, will + infinitive."),]
        default: return []
        }
    }

    // Дополнительные авторские тренировочные карточки. Они расширяют практику,
    // но не заменяют полный официальный открытый банк ФИПИ.
    private static func additionalTasks(subject: StudySubject, kind: ExamKind) -> [ExamTaskCard] {
        switch (subject, kind) {
        case (.math, .oge): return [
            task("moge5",5,"Проценты","Нахождение процента от числа","Найдите 15% от 240.",["Переведём процент в десятичную дробь: 15% = 0,15.","Умножим число на дробь: 240 · 0,15 = 36."],"36","Найдите 20% от 350.",["35","50","70","90"],2,"350 · 0,2 = 70."),
            task("moge6",6,"Геометрия","Углы треугольника","Два угла треугольника равны 45° и 65°. Найдите третий угол.",["Сумма углов треугольника равна 180°.","Третий угол: 180° − 45° − 65° = 70°."],"70°","Два угла равны 35° и 85°. Найдите третий угол.",["50°","60°","70°","80°"],2,"180° − 35° − 85° = 60°."),
        ]
        case (.math, .ege): return [
            task("mege5",5,"Показательные выражения","Свойства степеней","Вычислите: 2³ · 2².",["При умножении степеней с одинаковым основанием показатели складываются.","2³ · 2² = 2⁵ = 32."],"32","Чему равно 3² · 3³?",["81","162","243","729"],2,"3² · 3³ = 3⁵ = 243."),
            task("mege6",6,"Тригонометрия","Основное тригонометрическое значение","Найдите значение sin 30°.",["Это табличное значение синуса.","sin 30° = 1/2."],"0,5","Чему равно cos 60°?",["0","0,5","√3/2","1"],1,"cos 60° = 1/2 = 0,5."),
        ]
        case (.physics, .oge): return [
            task("poge5",5,"Давление","Давление твёрдого тела","Сила 200 Н действует на площадь 0,5 м². Найдите давление.",["Используем p = F/S.","p = 200 / 0,5 = 400 Па."],"400 Па","Сила 60 Н действует на площадь 3 м². Найдите давление.",["20 Па","60 Па","180 Па","240 Па"],0,"p = 60 / 3 = 20 Па."),
            task("poge6",6,"Мощность электрического тока","Связь напряжения, силы тока и мощности","Напряжение 12 В, ток 2 А. Найдите мощность.",["Используем формулу P = UI.","P = 12 · 2 = 24 Вт."],"24 Вт","При U = 6 В и I = 3 А мощность равна…",["2 Вт","9 Вт","18 Вт","36 Вт"],2,"P = UI = 6 · 3 = 18 Вт."),
        ]
        case (.physics, .ege): return [
            task("pege5",5,"Импульс тела","Импульс и масса","Масса тела 3 кг, скорость 4 м/с. Найдите модуль импульса.",["Импульс p = mv.","p = 3 · 4 = 12 кг·м/с."],"12 кг·м/с","Масса 2 кг, скорость 5 м/с. Импульс равен…",["2","5","10","25"],2,"p = mv = 2 · 5 = 10 кг·м/с."),
            task("pege6",6,"Количество теплоты","Нагревание вещества","Какое количество теплоты нужно для нагревания 2 кг воды на 5 °C? Удельная теплоёмкость 4200 Дж/(кг·°C).",["Используем Q = cmΔt.","Q = 4200 · 2 · 5 = 42000 Дж."],"42 кДж","Найдите Q для 1 кг воды при нагревании на 10 °C.",["4,2 кДж","10 кДж","42 кДж","420 кДж"],2,"Q = 4200 · 1 · 10 = 42000 Дж = 42 кДж."),
        ]
        case (.russian, .oge): return [
            task("roge5",5,"Грамматическая основа","Подлежащее и сказуемое","Найдите грамматическую основу: «Утром над рекой поднялся лёгкий туман». ",["Определяем, о ком или о чём говорится: туман.","Что сделал туман? Поднялся.","Грамматическая основа: туман поднялся."],"туман поднялся","Укажите грамматическую основу: «Вдали показались огни». ",["вдали показались","показались огни","огни показались","вдали огни"],2,"Подлежащее — «огни», сказуемое — «показались»."),
            task("roge6",6,"Сложное предложение","Различение простого и сложного предложения","Определи число грамматических основ: «Солнце скрылось, и на улице стало прохладно».",["Первая основа: солнце скрылось.","Вторая основа: стало прохладно.","Две грамматические основы означают, что предложение сложное."],"Две","Сколько основ в предложении «Ветер стих, и море успокоилось»?",["Одна","Две","Три","Ни одной"],1,"Основы: ветер стих; море успокоилось."),
        ]
        case (.russian, .ege): return [
            task("rege5",5,"Пунктуация","Обособление деепричастного оборота","Выберите правильный вариант: «Прочитав письмо ___ он улыбнулся».",["Деепричастный оборот обычно обособляется запятой.","Запятая закрывает оборот перед местоимением «он»."],"Прочитав письмо, он улыбнулся.","Где нужна запятая: «Закончив работу ___ ребята вышли»?",["Перед оборотом","После слова «работу»","После слова «ребята»","Запятая не нужна"],1,"Деепричастный оборот «закончив работу» отделяется запятой."),
            task("rege6",6,"Лексические нормы","Паронимы","Выберите правильное сочетание: «эффектный костюм» или «эффективный костюм».",["Эффектный означает производящий впечатление.","Эффективный означает действенный, результативный."],"Эффектный костюм","Выберите верное сочетание.",["Представить слово","Предоставить слово","Оплатить за билет","Надеть пальто на себя"],1,"Нормативно: предоставить слово; представить доклад; оплатить билет; надеть пальто."),
        ]
        case (.history, .oge): return [
            task("hoge5",5,"Хронология","Последовательность событий","Расположите события в хронологическом порядке: Крещение Руси; Куликовская битва; начало правления Ивана IV.",["Крещение Руси произошло в 988 году.","Куликовская битва состоялась в 1380 году.","Иван IV начал править самостоятельно в 1547 году."],"Крещение Руси → Куликовская битва → начало правления Ивана IV","Какое событие произошло раньше остальных?",["Куликовская битва","Крещение Руси","Начало правления Ивана IV","Все одновременно"],1,"988 год предшествует 1380 и 1547 годам."),
            task("hoge6",6,"Исторические источники","Работа с письменным источником","Какой источник относится к письменным историческим источникам?",["Письменные источники содержат информацию, зафиксированную текстом.","Летопись — историческое повествование, записанное письменно."],"Летопись","Что является письменным источником?",["Монета","Летопись","Орудие труда","Керамический сосуд"],1,"Летопись содержит письменную запись исторических событий."),
        ]
        case (.history, .ege): return [
            task("hege5",5,"Исторические даты","Соотнесение даты и события","С каким событием связан 1613 год в истории России?",["В 1613 году Земский собор избрал Михаила Фёдоровича Романова на царство."],"Избрание Михаила Романова","Какое событие относится к 1613 году?",["Крещение Руси","Избрание Михаила Романова","Полтавская битва","Отмена крепостного права"],1,"В 1613 году началось правление династии Романовых."),
            task("hege6",6,"Исторические понятия","Определение исторического термина","Что такое земство в Российской империи после реформы 1864 года?",["Земства — органы местного самоуправления.","Они занимались рядом хозяйственных и общественных вопросов на местах."],"Органы местного самоуправления","С какой реформой связано создание земств?",["Военной реформой 1874 года","Земской реформой 1864 года","Судебной реформой 1864 года","Денежной реформой"],1,"Земская реформа 1864 года ввела выборные органы местного самоуправления."),
        ]
        case (.social, .oge): return [
            task("soge5",5,"Экономика семьи","Доходы и расходы","Семья получила 60 000 рублей дохода и потратила 45 000 рублей. Каков остаток средств?",["Из дохода вычитаем расходы.","60 000 − 45 000 = 15 000 рублей."],"15 000 рублей","Доход семьи 50 000 рублей, расходы 42 000. Остаток равен…",["2 000","8 000","12 000","92 000"],1,"50 000 − 42 000 = 8 000 рублей."),
            task("soge6",6,"Социальные нормы","Виды социальных норм","Какая социальная норма закреплена в официальном законе?",["Правовые нормы устанавливаются или санкционируются государством и закрепляются в нормативных актах."],"Правовая норма","Какой признак отличает право от морали?",["Всегда основано только на традиции","Закрепляется в официальных нормативных актах","Не имеет общеобязательного характера","Передаётся только устно"],1,"Правовые нормы официально закреплены и обеспечиваются государством."),
        ]
        case (.social, .ege): return [
            task("sege5",5,"Рыночная экономика","Спрос и предложение","Что обычно происходит со спросом на товар при снижении его цены при прочих равных условиях?",["Закон спроса описывает обратную зависимость между ценой и величиной спроса.","При снижении цены величина спроса обычно увеличивается."],"Величина спроса увеличивается","Как изменяется величина спроса при росте цены при прочих равных условиях?",["Увеличивается","Снижается","Не меняется всегда","Становится равной предложению"],1,"По закону спроса повышение цены обычно уменьшает величину спроса."),
            task("sege6",6,"Политические институты","Функции парламента","Какова одна из основных функций парламента в демократическом государстве?",["Парламент осуществляет законодательную деятельность и принимает законы."],"Принятие законов","Какой орган обычно осуществляет законодательную власть?",["Суд","Парламент","Полиция","Центральный банк"],1,"Парламент является представительным законодательным органом."),
        ]
        case (.english, .oge): return [
            task("engoge5",5,"Future Simple","Выбор формы будущего времени","Complete: I think it ___ rain tomorrow.",["The sentence expresses a prediction about the future.","Use will + the base form of the verb."],"will","Choose the correct option: They ___ visit us next week.",["visits","visited","will","are visit"],2,"Future Simple: will + infinitive."),
            task("engoge6",6,"Prepositions","Предлоги времени","Complete: My birthday is ___ May.",["Use «in» with months, years and seasons."],"in","Choose the correct preposition: We have English ___ Monday.",["in","at","on","to"],2,"Use «on» with days of the week."),
        ]
        case (.english, .ege): return [
            task("enge5",5,"Passive Voice","Пассивный залог","Complete: The letter ___ yesterday.",["The action is performed on the subject, so use Passive Voice.","Past Simple Passive: was/were + past participle."],"was written","Choose the correct form: The room ___ every day.",["cleans","is cleaned","cleaned","is cleaning"],1,"Present Simple Passive: am/is/are + past participle."),
            task("enge6",6,"Linking words","Средства логической связи","Choose the best linker: It was raining; ___, we stayed at home.",["The second clause is the result of the first.","«Therefore» introduces a logical result."],"therefore","Choose the linker showing contrast.",["because","therefore","however","so"],2,"«However» introduces a contrast."),
        ]
        default: return []
        }
    }

    // Пять самостоятельных авторских прототипов на каждую экзаменационную позицию.
    // Это тематическая практика, а не утверждение, что каждый прототип дословно совпадает с форматом конкретного номера КИМ.
    static func makeVariants(subject: StudySubject, kind: ExamKind, number: Int, title: String) -> [ExamTaskVariant] {
        (1...5).map { v in
            let seed = number * 3 + v
            if subject == .english && ((kind == .oge && number == 35) || (kind == .ege && number == 37)) {
                let topic = ["school clubs", "weekend activities", "travelling", "healthy habits", "modern technology"][v - 1]
                let lower = kind == .oge ? 100 : 100
                let upper = kind == .oge ? 120 : 140
                let prompt = "You have received an email from your English-speaking friend. Your friend asks about \(topic). Write a reply (\(lower)–\(upper) words). Answer all three questions in the email and ask three questions about \(topic). Use an informal style."
                let sample = "Hi Alex,\n\nThanks for your email. It was great to hear from you. I think \(topic) are interesting because they help people learn new things and spend time with friends. I usually take part in related activities at weekends, when I have more free time. I also enjoy talking about them with my classmates because we often have different ideas.\n\nWhat do you like most about \(topic)? How often do you do it? Would you like to try something new this year?\n\nThat is all for now. I have to finish my homework. Write back soon!\nBest wishes,\nSam"
                return variant(v, prompt, ["Начни с неофициального приветствия и благодарности за письмо.", "Ответь на каждый из трёх вопросов исходного письма.", "Задай три дополнительных вопроса по теме.", "Раздели письмо на абзацы и используй естественные связки.", "Проверь объём: \(lower)–\(upper) слов.", "Проверь времена, порядок слов и формы глаголов."], sample, "Что обязательно должно быть в ответном письме?", ["Ответы на вопросы друга и три собственных вопроса", "Только описание своего дня", "Официальное заявление", "Список слов без предложений"], 0, "Письмо оценивается по полноте раскрытия пунктов, организации текста и языковому оформлению. Соблюдение объёма обязательно.", nil)
            }
            if subject == .english && kind == .ege && number == 38 {
                let reading = 25 + v * 3, sport = 40 + v * 2, video = 20 + v
                let prompt = "You are doing a project on teenagers’ free-time activities. The survey results are: reading — \(reading)%; sport — \(sport)%; watching videos — \(video)%. Write a 200–250-word report. State the aim, select and report 2–3 facts, make a comparison, identify a possible problem and suggest a solution, and express your opinion."
                let sample = "The aim of my project is to find out how teenagers spend their free time. The table presents the results of a survey and compares three popular activities: reading, doing sport and watching videos.\n\nAccording to the data, sport is the most popular activity: it is chosen by \(sport)% of the teenagers. Reading is preferred by \(reading)% of respondents, while \(video)% say that watching videos is their favourite way to relax. Thus, the difference between sport and reading is \(sport-reading) percentage points. The figures show that teenagers choose both active and quiet activities.\n\nOne possible problem is that watching videos can take too much time, especially if teenagers use their phones late in the evening. As a result, they may have less time for exercise, homework or sleep. A possible solution is to plan screen-free periods and organise more free sports activities at school.\n\nIn my opinion, a good free-time routine should be balanced. Sport helps people stay fit, while reading develops imagination and vocabulary. Watching videos can also be useful if teenagers choose educational content. To sum up, it is important to combine different activities and control the time spent online."
                return variant(v, prompt, ["Во вступлении назови цель проекта.", "Выбери 2–3 факта из таблицы и точно укажи числа.", "Сделай сравнение показателей.", "Назови проблему, которую можно вывести из данных.", "Предложи конкретное решение.", "Добавь собственное мнение и проверь объём 200–250 слов."], sample, "Какие элементы обязательны в проектном высказывании?", ["Цель, факты, сравнение, проблема, решение и мнение", "Только перечисление чисел", "Личное письмо другу", "Только вступление и заключение"], 0, "Задание требует не просто переписать данные, а интерпретировать их и дать аргументированное собственное мнение.", "Reading: \(reading)%\nSport: \(sport)%\nVideos: \(video)%")
            }
            // Аудирование и чтение получают отдельные задания с коротким текстом,
            // а не ошибочно переиспользуют случайный грамматический тест.
            if subject == .english && ((kind == .oge && (1...19).contains(number)) || (kind == .ege && (1...18).contains(number))) {
                let isListening = kind == .oge ? number <= 11 : number <= 9
                let items: [(String, String, [String], Int, String)] = [
                    ("A school science club meets twice a week. On Tuesdays students build simple models, and on Fridays they prepare short presentations. New members can join at the beginning of each month.", "When can a new student join the club?", ["Every Tuesday", "Every Friday", "At the beginning of each month", "Only in summer"], 2, "В последнем предложении прямо сказано, что новые участники могут присоединиться в начале каждого месяца."),
                    ("The town library has introduced a quiet study room. It is open from 9 a.m. to 7 p.m. on weekdays. Students can reserve a desk online, but they must bring their library card.", "What must students bring?", ["A laptop", "A library card", "A printed timetable", "A letter from a teacher"], 1, "В тексте указано: students must bring their library card."),
                    ("A local sports centre is organising a cycling event on Saturday. The route is twelve kilometres long. Participants should arrive thirty minutes before the start and wear a helmet.", "What should participants do before the event?", ["Arrive early and wear a helmet", "Bring a football", "Run the route first", "Pay at the finish"], 0, "Участникам нужно прибыть за 30 минут и надеть шлем."),
                    ("The school newspaper is looking for students who enjoy writing or taking photos. The first meeting will be held in Room 18 after classes on Wednesday. No previous experience is required.", "Who can join the newspaper team?", ["Only professional photographers", "Only final-year students", "Students interested in writing or photography", "Teachers only"], 2, "В объявлении приглашаются учащиеся, которым интересны тексты или фотография; опыт не обязателен."),
                    ("A family visited a nature reserve during the spring holidays. They followed a marked path, watched birds from a wooden platform and learned that visitors must not leave litter in the forest.", "What rule did the visitors learn?", ["Do not feed every bird", "Do not leave rubbish in the forest", "Do not use the marked path", "Do not visit in spring"], 1, "В последней части текста прямо названо правило: нельзя оставлять мусор в лесу.")
                ]
                let item = items[v - 1]
                let section = isListening ? "Аудирование · скрипт для самостоятельной тренировки" : "Чтение · понимание письменного текста"
                let prompt = isListening
                    ? "\(section)\n\nПрослушай текст (в этой версии он дан скриптом для проверки понимания):\n\n\(item.0)\n\n\(item.1)"
                    : "\(section)\n\nПрочитай текст и ответь на вопрос.\n\n\(item.0)\n\n\(item.1)"
                return variant(v, prompt,
                               ["Определи ключевые слова вопроса.", "Найди в тексте предложение, в котором содержится нужная информация.", "Сопоставь варианты ответа с точным смыслом текста.", "Исключи ответы, которые противоречат тексту или в нём не упоминаются.", "Проверь, что выбранный ответ подтверждается конкретной фразой."],
                               item.2[item.3], item.1, item.2, item.3, item.4, nil)
            }
            if subject == .english && kind == .oge && (29...34).contains(number) {
                let items: [(String, String, [String], Int, String)] = [
                    ("We had to make a quick ___ before the lesson started. (DECIDE)", "Form a noun from the word in brackets.", ["decide", "decision", "decisive", "deciding"], 1, "После артикля a требуется существительное: decision."),
                    ("The museum was very ___, so we stayed there for hours. (INTEREST)", "Form an adjective from the word in brackets.", ["interest", "interestingly", "interesting", "interestedly"], 2, "Для характеристики музея нужна форма прилагательного interesting."),
                    ("Our teacher explained the rule ___ and clearly. (PATIENT)", "Form an adverb from the word in brackets.", ["patient", "patience", "patiently", "impatient"], 2, "Глагол explained характеризуется наречием: patiently."),
                    ("It is ___ to cross the road without looking. (DANGER)", "Form an adjective from the word in brackets.", ["danger", "dangerous", "dangerously", "endanger"], 1, "После конструкции It is требуется прилагательное: dangerous."),
                    ("Regular reading can improve your ___. (KNOW)", "Form a noun from the word in brackets.", ["known", "knowledge", "knowledgeable", "knowingly"], 1, "После притяжательного местоимения your требуется существительное: knowledge.")
                ]
                let item = items[v - 1]
                return variant(v, item.0, ["Определи, какая часть речи нужна по месту пропуска.", "Установи, какая приставка или суффикс образует нужную форму.", "Проверь написание и грамматическую роль полученного слова."], item.2[item.3], item.1, item.2, item.3, item.4, nil)
            }
            if subject == .english && kind == .ege && (30...36).contains(number) {
                let items: [(String, String, [String], Int, String)] = [
                    ("The new school project was a great ___ and attracted many students.", "Choose the word that best completes the sentence.", ["success", "successful", "successfully", "succeed"], 0, "После a great требуется существительное success."),
                    ("We need to ___ the information before making a decision.", "Choose the correct verb.", ["analysis", "analytical", "analyse", "analysed"], 2, "После частицы to употребляется начальная форма глагола analyse."),
                    ("The guide gave us a ___ explanation of the experiment.", "Choose the correct adjective.", ["clear", "clearly", "clarity", "clearerly"], 0, "Перед существительным explanation нужна форма прилагательного clear."),
                    ("The museum is ___ located near the railway station.", "Choose the correct adverb.", ["convenience", "convenient", "conveniently", "convenientness"], 2, "Наречие conveniently относится к глагольной форме is located."),
                    ("The scientist's discovery had a major ___ on modern medicine.", "Choose the correct noun.", ["affect", "effect", "effective", "effectively"], 1, "Устойчивая конструкция — have an effect on." )
                ]
                let item = items[v - 1]
                return variant(v, item.0, ["Прочитай предложение целиком и определи смысл пропуска.", "Определи требуемую часть речи по грамматической позиции.", "Сравни значения однокоренных вариантов.", "Подставь выбранное слово и перечитай предложение."], item.2[item.3], item.1, item.2, item.3, item.4, nil)
            }
            if subject == .english && kind == .ege && number == 40 {
                let prompt = "Рассмотри объявление.\n\nSCIENCE MUSEUM\nOpen: Tuesday–Sunday, 10:00–18:00\nStudent ticket: €6\nSpecial planetarium show: Saturday, 14:00\n\nYou are planning to visit the museum. Ask four questions to find out about the details that are important to you."
                return variant(v, prompt, ["Сформулируй четыре разных вопроса по объявлению.", "Уточни часы работы, цену, условия посещения или расписание показа.", "Используй вопросительный порядок слов и подходящие вопросительные слова.", "Не задавай вопрос, на который объявление уже даёт прямой ответ, если он не является предметом уточнения."], "Возможные вопросы: Is the museum open on Monday? Can I buy a student ticket online? How long does the planetarium show last? Do I need to book a place in advance?", "Какова задача устной части №2 ЕГЭ по английскому?", ["Прочитать текст вслух", "Задать четыре вопроса по объявлению", "Написать письмо", "Пересказать объявление"], 1, "В задании нужно сформулировать четыре вопроса по предложенной рекламной информации.", nil)
            }
            if subject == .english && kind == .ege && number == 41 {
                let prompt = "Ответь на вопросы интервью о школьных предметах.\n\n1) What is your favourite school subject?\n2) How often do you use the Internet for studying?\n3) Do you prefer individual or group projects? Why?\n4) What skill would you like to develop?\n5) How can schools make lessons more interesting?"
                return variant(v, prompt, ["Ответь на каждый вопрос полным предложением.", "Добавляй причину или пример, когда вопрос содержит Why или How.", "Используй разные грамматические конструкции.", "Сохраняй связь с вопросом и не уходи от темы."], "1) My favourite subject is physics because it explains how the world works. 2) I use the Internet for studying several times a week. 3) I prefer group projects because students can share ideas. 4) I would like to develop my public-speaking skills. 5) Schools can use experiments and practical tasks to make lessons more interesting.", "Что улучшает ответ в интервью?", ["Односложное слово без пояснения", "Полный ответ с конкретной причиной или примером", "Повтор вопроса без ответа", "Смена темы"], 1, "Ответ должен быть связным, по существу вопроса и с достаточной языковой развёрнутостью.", nil)
            }
            if subject == .english && ((kind == .oge && (36...38).contains(number)) || (kind == .ege && (39...42).contains(number))) {
                let oral = kind == .oge ? number - 35 : number - 38
                switch oral {
                case 1:
                    let text = "Many teenagers enjoy spending time outdoors. They meet friends, play sports and discover interesting places in their town. Outdoor activities help people stay active and feel better."
                    return variant(v, "Прочитай вслух текст, соблюдая произношение, смысловые паузы и интонацию.\n\n\(text)", ["Прочитай текст про себя и раздели его на смысловые группы.", "Не пропускай окончания и служебные слова.", "Соблюдай естественный темп и интонацию.", "Не делай длинных пауз внутри словосочетаний."], "Текст прочитан полностью, без пропусков и грубых фонетических ошибок.", "Что важно при чтении вслух?", ["Максимальная скорость", "Точное произношение, паузы и интонация", "Игнорирование знаков препинания", "Замена сложных слов"], 1, "Оцениваются правильность чтения, произношение и интонация.", nil)
                case 2:
                    return variant(v, "Ответь на вопросы по теме «Школьная жизнь»: What is your favourite school subject? How do you prepare for tests? Do you prefer studying alone or with friends? Why?", ["Отвечай полными предложениями.", "На вопрос Why добавь объяснение.", "Не уходи от темы и не повторяй вопрос целиком."], "My favourite subject is physics because it helps me understand how the world works. I prepare for tests by making short notes. I prefer studying with friends because we can explain difficult things to each other.", "Как лучше отвечать на вопрос Why?", ["Только yes или no", "Добавить причину или пример", "Повторить вопрос", "Сменить тему"], 1, "Полный ответ содержит мысль и короткое объяснение.", nil)
                case 3:
                    return variant(v, "Изучи объявление: ‘The Science Club meets every Thursday at 4 p.m. in Room 12. To join, send a message to the club teacher.’ Ответь: What day does the club meet? Where does it take place? How can students join?", ["Найди в объявлении точную информацию.", "Ответь в том же порядке, что и вопросы.", "Не добавляй сведений, которых нет в объявлении."], "Every Thursday. / In Room 12. / Send a message to the club teacher.", "Откуда брать ответы на вопросы по объявлению?", ["Из собственного опыта", "Только из текста объявления", "Из предположений", "Из заголовка экзамена"], 1, "Нужно извлечь конкретные факты из объявления.", nil)
                default:
                    let topic = ["school clubs", "weekend activities", "travelling", "healthy habits", "technology"][v - 1]
                    let prompt = "Give a short talk about \(topic). Speak for about 1.5–2 minutes. Explain why the topic is important, what you personally do, one advantage and one disadvantage, and what you would recommend to a friend."
                    let sample = "I would like to talk about \(topic). I think it is an important part of modern life. Personally, I try to choose activities that are useful and enjoyable. One advantage is that they help people learn new skills and communicate. However, it is important to manage time. I would recommend trying it with friends first. To sum up, a balanced approach is the best choice."
                    return variant(v, prompt, ["Начни с обозначения темы.", "Раскрой все пункты плана по порядку.", "Используй связки: firstly, moreover, however, finally.", "Подкрепи мнение примером.", "Заверши коротким выводом."], sample, "Что делает монолог связным?", ["Несвязанные фразы", "Логичный план и слова-связки", "Повтор одной мысли", "Ответы одним словом"], 1, "Монолог оценивается по решению коммуникативной задачи, организации и языковому оформлению.", nil)
                }
            }
            if subject == .russian && ((kind == .ege && number == 27) || (kind == .oge && number == 13)) {
                let items = [
                    ("Почему важно сохранять память о прошлом?", "Память о прошлом помогает человеку понимать причины событий и видеть последствия поступков. Она связывает поколения и позволяет не повторять ошибки.", "Историческая память сохраняет опыт общества и помогает осмыслить настоящее."),
                    ("Как проявляется настоящая дружба?", "Настоящая дружба проверяется не только радостными событиями. Она особенно заметна тогда, когда человеку трудно и ему нужна поддержка.", "Верный друг не отворачивается в сложной ситуации и помогает не ради выгоды."),
                    ("Почему человек должен бережно относиться к природе?", "Природа не является неисчерпаемым ресурсом. От отношения людей к окружающему миру зависит качество жизни нынешних и будущих поколений.", "Ответственное поведение каждого человека помогает сохранить природные богатства."),
                    ("Какую роль играет книга в жизни человека?", "Книга помогает человеку увидеть чужой опыт, задуматься о нравственном выборе и расширить представление о мире.", "Чтение развивает мышление, воображение и способность понимать других людей."),
                    ("Почему важно уметь признавать свои ошибки?", "Признание ошибки требует честности и мужества. Оно позволяет исправить последствия поступка и изменить собственное поведение.", "Человек развивается, когда способен честно оценить свои действия и сделать выводы.")
                ]
                let item = items[v - 1]
                let prompt = "Прочитайте авторский учебный фрагмент.\n\n«\(item.0) \(item.1)»\n\nНапишите связное сочинение-рассуждение по поставленной проблеме. Сформулируйте тезис, подтвердите его примерами из текста, объясните их смысловую связь и сделайте вывод. Для ЕГЭ дополнительно раскройте позицию автора и обоснуйте собственное отношение по критериям задания 27."
                return variant(v, prompt, ["Сформулируйте проблему текста точным вопросом.", "Передайте позицию автора — ответ на этот вопрос.", "Приведите первый пример из текста и обязательно поясните, что именно он показывает.", "Приведите второй пример и отдельно поясните его значение.", "Объясните смысловую связь между примерами.", "Сформулируйте собственную позицию и обоснуйте её.", "Сделайте вывод и проверьте логику, речевые повторы, орфографию и пунктуацию."], "Возможный тезис: \(item.0)\nПозиция автора: \(item.1)\nСобственная позиция: я согласен с этой мыслью, потому что \(item.2)\nВывод: таким образом, \(item.2)", "Что должно входить в комментарий к проблеме?", ["Два примера из текста, пояснения и смысловая связь", "Только пересказ текста", "Только личное мнение", "Перечень грамматических основ"], 0, "Сочинение должно быть логичным и опираться на исходный текст. Для ЕГЭ особенно важно не пропустить комментарий, пояснения к двум примерам и смысловую связь между ними. Для ОГЭ ориентируйся на выбранный формат 13.1, 13.2 или 13.3.", nil)
            }
            if subject == .history && kind == .ege && number == 22 {
                let theses = [
                    ("Преобразования Петра I укрепили централизованное государство.", "В 1711 году был учреждён Правительствующий сенат, ставший высшим органом управления и надзора.", "В 1722 году введена Табель о рангах, упорядочившая государственную службу."),
                    ("Реформы Александра II изменили общественную и государственную жизнь России.", "Манифест 1861 года отменил крепостное право.", "Земская реформа 1864 года создала выборные органы местного самоуправления."),
                    ("Победа в Отечественной войне 1812 года укрепила международное положение России.", "Разгром армии Наполеона и изгнание французских войск укрепили военный авторитет России.", "Заграничные походы 1813–1814 годов привели к участию России в освобождении Европы от наполеоновского господства."),
                    ("Индустриализация СССР изменила экономическую структуру страны.", "Строительство предприятий тяжёлой промышленности увеличило промышленный потенциал государства.", "Развитие энергетики и транспорта обеспечило промышленное строительство."),
                    ("Культурная политика Петра I была частью модернизации России.", "В 1703 году начала выходить газета «Ведомости».", "В 1724 году была учреждена Академия наук.")
                ]
                let item = theses[v - 1]
                let prompt = "Подтвердите тезис двумя историческими аргументами: «\(item.0)». Каждый аргумент должен содержать конкретный исторический факт и пояснение его связи с тезисом. Используйте материал истории России."
                return variant(v, prompt, ["Выделите ключевую мысль тезиса.", "Подберите первый конкретный факт и дату.", "Объясните, почему этот факт подтверждает тезис.", "Подберите второй самостоятельный факт.", "Поясните второй факт и проверьте хронологию."], "Аргумент 1. \(item.1) Этот факт подтверждает тезис, поскольку показывает конкретное изменение государственного устройства или общественной жизни.\n\nАргумент 2. \(item.2) Этот факт также подтверждает тезис, так как отражает отдельное направление преобразований.\n\nВывод: оба факта непосредственно связаны с тезисом.", "Что должно быть в каждом историческом аргументе?", ["Только фамилия деятеля", "Конкретный факт и пояснение его связи с тезисом", "Общая оценка без фактов", "Любая дата без объяснения"], 1, "Недостаточно назвать событие: необходимо объяснить, как факт доказывает тезис.", nil)
            }
            if subject == .social && kind == .oge && number == 17 {
                let price = 100 + v * 20, highPrice = 120 + v * 20
                let highDemand = 90 - v * 5, lowDemand = 60 - v * 3
                let prompt = "Изучите условную таблицу спроса на товар при прочих равных условиях. При цене \(price) рублей величина спроса составляет \(highDemand) условных единиц; при цене \(highPrice) рублей — \(lowDemand) единиц.\n\n1) Сформулируйте тенденцию. 2) Сделайте вывод. 3) Приведите аргумент, объясняющий зависимость."
                return variant(v, prompt, ["Сравните обе цены и обе величины спроса.", "Опишите направление изменения спроса.", "Сформулируйте вывод на основе чисел.", "Объясните результат законом спроса: при прочих равных условиях повышение цены обычно сопровождается снижением величины спроса."], "Тенденция: при повышении цены с \(price) до \(highPrice) рублей величина спроса снижается с \(highDemand) до \(lowDemand) условных единиц.\nВывод: наблюдается обратная зависимость цены и величины спроса.\nАргумент: при более высокой цене часть покупателей отказывается от покупки или сокращает объём приобретаемого товара.", "Что требуется в ответе на анализ социальной информации?", ["Переписать данные без вывода", "Сформулировать вывод и подкрепить его данными и аргументом", "Дать только определение рынка", "Описать личные покупки"], 1, "Развёрнутый ответ должен опираться на конкретные числа, содержать самостоятельный вывод и поясняющий аргумент.", "Цена: \(price) → \(highPrice) руб.\nСпрос: \(highDemand) → \(lowDemand)")
            }
            if subject == .social && kind == .oge && (18...20).contains(number) {
                let sources = [
                    ("Семья помогает человеку усваивать нормы общения, заботы и взаимной ответственности. В ней ребёнок получает первый опыт сотрудничества и распределения обязанностей.", "Назовите две функции семьи и приведите пример проявления одной из них.", "Семья выполняет воспитательную и эмоциональную функции. Например, родители учат ребёнка соблюдать правила общения и поддерживают его в трудной ситуации."),
                    ("Образование передаёт знания и культурный опыт, помогает человеку освоить профессию и участвовать в жизни общества. Оно также развивает критическое мышление.", "Назовите две социальные задачи образования и поясните одну из них.", "Образование обеспечивает передачу знаний и социализацию. Например, совместные проекты учат сотрудничеству и ответственности."),
                    ("Государственный бюджет отражает доходы и расходы страны. Налоги составляют важную часть доходов, из которых финансируются общественные услуги.", "Назовите два направления расходов бюджета и объясните их общественное значение.", "К расходам относятся образование и здравоохранение. Они обеспечивают доступ граждан к обучению и медицинской помощи."),
                    ("Выборы позволяют гражданам участвовать в формировании органов власти. Для демократического процесса важны равенство голосов, свобода волеизъявления и периодичность выборов.", "Укажите два признака демократических выборов и поясните значение одного из них.", "Признаки: всеобщность и равенство. Равенство означает, что голос каждого избирателя имеет одинаковую юридическую силу."),
                    ("Правовые нормы устанавливаются или признаются государством и обеспечиваются его принудительной силой. Они регулируют общественные отношения и закрепляют права и обязанности.", "Назовите два признака нормы права и приведите пример её действия.", "Норма права общеобязательна и формально определена. Например, правило дорожного движения обязательно для всех участников движения.")
                ]
                let item = sources[v - 1]
                let prompt = "Тренировочная модель позиции №\(number) ОГЭ-2027 · работа с текстом.\n\n\(item.0)\n\n\(item.1)"
                return variant(v, prompt, ["Прочитайте текст и найдите основную мысль.", "Выделите социальное понятие, к которому относится вопрос.", "Составьте ответ из двух самостоятельных пунктов, если это требуется.", "Каждый пример или пояснение свяжите с формулировкой задания.", "Проверьте, что ответ опирается на текст и не подменён общими рассуждениями."], item.2, "Как сделать развёрнутый ответ по тексту?", ["Пересказать текст без ответа", "Выписать несвязанные термины", "Ответить по пунктам и пояснить связь с текстом", "Добавить личную историю вместо аргумента"], 2, "Пояснение должно раскрывать смысл названного признака или примера и прямо отвечать на вопрос. Это авторская тренировочная модель, а не дословный КИМ.", nil)
            }
            if subject == .social && kind == .ege && (17...25).contains(number) {
                let topics = [
                    ("Роль образования в современном обществе", "образование", "передача знаний; социализация; подготовка к профессиональной деятельности"),
                    ("Конкуренция и развитие рынка", "конкуренция", "соперничество производителей; повышение качества; выбор для потребителя"),
                    ("Гражданское общество и государство", "гражданское общество", "добровольные объединения; защита интересов; общественный контроль"),
                    ("Социальная мобильность", "социальная мобильность", "изменение социального статуса; вертикальная мобильность; горизонтальная мобильность"),
                    ("Правовое государство", "правовое государство", "верховенство права; разделение властей; гарантии прав и свобод")
                ]
                let item = topics[v - 1]
                let prompt: String
                let solution: [String]
                let answer: String
                switch number {
                case 17:
                    prompt = "Прочитайте фрагмент о теме «\(item.0)».\n\nВ общественной жизни люди и организации взаимодействуют, создавая устойчивые правила и институты. Эти процессы влияют на положение личности и развитие общества.\n\n1) Назовите понятие: \(item.1). 2) Укажите два признака или проявления понятия. 3) Сделайте вывод о его роли в обществе."
                    solution = ["Определите центральное обществоведческое понятие по формулировке.", "Выберите два признака, которые действительно относятся к этому понятию.", "Сформулируйте вывод и свяжите его с ролью понятия в общественной жизни."]
                    answer = "Понятие: \(item.1). Признаки и проявления: \(item.2). Вывод: данное явление влияет на устойчивость общественных отношений и возможности развития личности."
                case 18:
                    prompt = "Приведите три развёрнутых примера, иллюстрирующих тему «\(item.0)». Каждый пример должен относиться к отдельной сфере или ситуации и содержать пояснение."
                    solution = ["Выберите три разные жизненные ситуации.", "В каждом примере укажите конкретного участника или организацию и действие.", "Поясните, как именно пример иллюстрирует тему.", "Проверьте, что примеры не повторяют друг друга."]
                    answer = "Пример 1: школа организует дополнительные занятия — это показывает передачу знаний. Пример 2: работодатель обучает новых сотрудников — пример подготовки к профессии. Пример 3: общественная организация проводит открытые лекции — пример распространения знаний за пределами школы."
                case 19, 23:
                    prompt = "Составьте сложный план по теме «\(item.0)». План должен содержать не менее трёх основных пунктов, раскрытых подпунктами (не менее двух пунктов с подпунктами)."
                    solution = ["Сформулируйте тему как центральную проблему.", "Выделите логические разделы: понятие, признаки, функции, формы и значение.", "Включите подпункты, раскрывающие содержание каждого раздела.", "Проверьте, что пункты не дублируют друг друга и раскрывают тему."]
                    answer = "1. Понятие \(item.1). 2. Основные признаки: \(item.2). 3. Формы и виды проявления. 4. Значение для личности и общества. 5. Современные проблемы и пути решения."
                case 20:
                    prompt = "Обоснуйте необходимость развития темы «\(item.0)». Приведите не менее двух связанных аргументов с опорой на обществоведческие знания и причинно-следственные связи."
                    solution = ["Раскройте смысл утверждения и обозначьте позицию.", "Сформулируйте первый аргумент, используя обществоведческое понятие.", "Сформулируйте второй самостоятельный аргумент.", "Поясните причинно-следственную связь в каждом аргументе."]
                    answer = "Развитие темы важно, поскольку \(item.2). Во-первых, это создаёт условия для устойчивого взаимодействия людей и организаций. Во-вторых, способствует реализации прав и интересов граждан и повышает качество общественной жизни."
                case 21, 22:
                    prompt = "Прочитайте фрагмент по теме «\(item.0)».\n\nОбщественные институты и нормы помогают людям согласовывать интересы и решать общие задачи. Их эффективность зависит от правил, ответственности участников и защиты прав.\n\nОтветьте на вопрос: какие два признака или механизма раскрываются в тексте? Подтвердите ответ обществоведческими понятиями."
                    solution = ["Найдите в тексте тезис, который прямо отвечает на вопрос.", "Назовите два механизма или признака точными терминами.", "Поясните каждый термин через содержание фрагмента.", "Не заменяйте анализ текста пересказом общего курса."]
                    answer = "В тексте раскрываются согласование интересов и действие общественных норм. Они помогают участникам предвидеть поведение друг друга и разрешать конфликты на основе общих правил."
                case 24:
                    prompt = "Решите правовую ситуацию. Несовершеннолетний гражданин заключил договор на покупку дорогостоящей вещи без согласия законного представителя. Определите, какие обстоятельства нужно проверить для оценки действительности сделки, и объясните правовой подход."
                    solution = ["Определите возраст участника и характер сделки.", "Установите, относится ли сделка к мелким бытовым или требует согласия законного представителя.", "Не делайте категоричный вывод без проверки условий и применимой нормы права.", "Сформулируйте правовой вывод и укажите, какие дополнительные факты важны."]
                    answer = "Нужно установить возраст, вид и стоимость покупки, а также наличие согласия законного представителя. Правовая оценка зависит от объёма дееспособности несовершеннолетнего и конкретных обстоятельств сделки."
                default:
                    prompt = "Подготовьте развёрнутый ответ по теме «\(item.0)». Раскройте понятие, назовите не менее двух признаков, объясните одну функцию и приведите пример."
                    solution = ["Дайте точное определение понятия.", "Назовите два существенных признака.", "Раскройте одну функцию или роль явления.", "Приведите конкретный пример и поясните его связь с темой."]
                    answer = "Понятие: \(item.1). Признаки: \(item.2). Оно выполняет важную общественную функцию, поскольку регулирует взаимодействие людей и организаций. Пример: общественная организация помогает гражданам совместно защищать законные интересы."
                }
                return variant(v, prompt, solution, answer, "Что делает развёрнутый ответ по обществознанию убедительным?", ["Набор терминов без связей", "Определение, объяснение и конкретный пример", "Только личное мнение", "Пересказ вопроса"], 1, "Развёрнутый ответ должен содержать точные понятия, самостоятельные пояснения и примеры, связанные с поставленной задачей. Все примеры в этой карточке авторские.", nil)
            }
            switch subject {
            case .math:
                switch (number + v) % 5 {
                case 0:
                    let a = 2 + seed % 7, b = 3 + seed % 9, x = 2 + seed % 8
                    let c = a * x + b
                    return variant(v, "Решите уравнение: \(a)x + \(b) = \(c).", ["Перенесём свободный член: \(a)x = \(c - b).", "Разделим обе части на \(a): x = \(x)."], "\(x)", "Каков корень уравнения \(a)x + \(b) = \(c)?", ["\(x-1)", "\(x)", "\(x+1)", "\(c)"], 1, "Подстановка x = \(x) даёт равенство: \(a * x) + \(b) = \(c).", nil)
                case 1:
                    let base = 40 + (seed % 6) * 20, percent = 10 + (seed % 4) * 5, result = base * percent / 100
                    return variant(v, "Найдите \(percent)% от числа \(base).", ["Переведём процент в дробь: \(percent)/100.", "Вычислим: \(base) · \(percent)/100 = \(result)."], "\(result)", "Чему равны \(percent)% от \(base)?", ["\(result)", "\(base-result)", "\(base+result)", "\(percent)"], 0, "Чтобы найти процент от числа, умножаем число на процент и делим на 100.", nil)
                case 2:
                    let a = 3 + seed % 8, b = 4 + seed % 6, area = a*b
                    return variant(v, "Прямоугольник имеет стороны \(a) см и \(b) см. Найдите его площадь.", ["Площадь прямоугольника равна произведению соседних сторон.", "S = \(a) · \(b) = \(area) см²."], "\(area) см²", "Найдите площадь прямоугольника со сторонами \(a) и \(b).", ["\(a+b) см²", "\(area) см²", "\(2*(a+b)) см²", "\(area+2) см²"], 1, "Площадь прямоугольника S = ab.", "┌──────────────┐\n│              │  \(b) см\n└──────────────┘\n      \(a) см")
                case 3:
                    let red = 2 + seed % 5, blue = 3 + seed % 6, total = red+blue
                    return variant(v, "В коробке \(red) красных и \(blue) синих шаров. Найдите вероятность достать красный шар.", ["Всего шаров: \(red) + \(blue) = \(total).", "Вероятность: P = \(red)/\(total)."], "\(red)/\(total)", "Какова вероятность достать красный шар?", ["\(red)/\(total)", "\(blue)/\(total)", "1/\(total)", "1/2"], 0, "Вероятность равна отношению числа благоприятных исходов к числу всех равновозможных исходов.", "○ красный: \(red)\n○ синий:   \(blue)")
                default:
                    let a = 2 + seed % 6, b = 2 + seed % 5, c = a+b
                    return variant(v, "Катеты прямоугольного треугольника равны \(a) см и \(b) см. Найдите гипотенузу.", ["По теореме Пифагора: c² = a² + b².", "c² = \(a*a) + \(b*b) = \(a*a+b*b).", "Гипотенуза равна √\(a*a+b*b) см."], "√\(a*a+b*b) см", "Как называется сторона напротив прямого угла?", ["Катет", "Медиана", "Гипотенуза", "Биссектриса"], 2, "Гипотенуза — сторона прямоугольного треугольника, лежащая напротив прямого угла.", "      /|\n     / | \(a)\n    /__|\n   \(b)   ∟")
                }
            case .physics:
                switch (number + v) % 5 {
                case 0:
                    let speed = 5 + seed % 16, time = 2 + seed % 5, path = speed*time
                    return variant(v, "Тело движется равномерно со скоростью \(speed) м/с в течение \(time) с. Найдите путь.", ["При равномерном движении s = vt.", "s = \(speed) · \(time) = \(path) м."], "\(path) м", "Какой путь пройдёт тело за \(time) с?", ["\(speed+time) м", "\(path) м", "\(path+speed) м", "\(speed) м"], 1, "Путь равен произведению скорости на время.", "[тело] ───────→\n v = \(speed) м/с; t = \(time) с")
                case 1:
                    let mass = 2 + seed % 8, volume = 2 + seed % 5, density = mass
                    return variant(v, "Масса тела \(mass*100) г, объём \(volume*100) см³. Найдите плотность.", ["Плотность ρ = m/V.", "ρ = \(mass*100)/\(volume*100) = \(Double(mass)/Double(volume)) г/см³."], "\(Double(mass)/Double(volume)) г/см³", "Какую физическую величину находят делением массы на объём?", ["Силу", "Плотность", "Мощность", "Давление"], 1, "Плотность показывает массу единицы объёма вещества.", "   ┌─────┐\n   │ тело│  V = \(volume*100) см³\n   └─────┘\n   m = \(mass*100) г")
                case 2:
                    let u = 6 + seed % 18, r = 2 + seed % 6, i = u/r
                    return variant(v, "Напряжение на резисторе \(u) В, сопротивление \(r) Ом. Найдите силу тока.", ["По закону Ома I = U/R.", "I = \(u)/\(r) = \(Double(u)/Double(r)) А."], "\(Double(u)/Double(r)) А", "Как записывается закон Ома для участка цепи?", ["I = U/R", "I = UR", "I = R/U", "I = U + R"], 0, "Сила тока равна напряжению, делённому на сопротивление.", " ┌──[ R = \(r) Ом ]──┐\n │                  │\n └──── U = \(u) В ───┘")
                case 3:
                    let m = 2 + seed % 7, a = 2 + seed % 5, f = m*a
                    return variant(v, "На тело массой \(m) кг действует равнодействующая сила \(f) Н. Найдите ускорение.", ["По второму закону Ньютона F = ma.", "a = F/m = \(f)/\(m) = \(a) м/с²."], "\(a) м/с²", "Какова формула второго закона Ньютона?", ["F = ma", "F = m/a", "F = a/m", "F = mv"], 0, "Ускорение равно равнодействующей силе, делённой на массу.", "      ↑ F = \(f) Н\n    [ тело ]  m = \(m) кг\n      ↓")
                default:
                    let m = 2 + (seed % 3) * 2, velocity = 2 + seed % 5, energy = m*velocity*velocity/2
                    return variant(v, "Масса тела \(m) кг, скорость \(velocity) м/с. Найдите кинетическую энергию.", ["Используем Eₖ = mv²/2.", "Eₖ = \(m) · \(velocity)² / 2 = \(energy) Дж."], "\(energy) Дж", "От чего зависит кинетическая энергия?", ["Только от высоты", "От массы и квадрата скорости", "Только от температуры", "Только от объёма"], 1, "Кинетическая энергия зависит от массы тела и квадрата его скорости.", nil)
                }
            case .russian:
                let items: [(String,String,String,[String],Int,String)] = [
                    ("Вставьте пропущенную букву: в_да.","Вставьте пропущенную букву.","вода",["а", "о", "и", "е"],1,"Проверяемая гласная определяется подбором однокоренного слова с ударением: во́ды."),
                    ("Выберите предложение с верно поставленной запятой.","Какой вариант пунктуации верен?","Когда стемнело, мы вернулись домой.",["Когда стемнело мы, вернулись домой.","Когда стемнело, мы вернулись домой.","Когда, стемнело мы вернулись домой.","Когда стемнело мы вернулись, домой."],1,"Запятая отделяет придаточную часть сложноподчинённого предложения."),
                    ("Определите грамматическую основу: «Весенний ветер быстро высушил дорожки».","Что является грамматической основой?","ветер высушил",["весенний ветер", "быстро высушил", "ветер высушил", "высушил дорожки"],2,"Подлежащее — ветер, сказуемое — высушил."),
                    ("Выберите предложение, в котором НЕ с глаголом написано раздельно.","Как пишется НЕ с глаголами?","не заметил",["недоумевал", "ненавидел", "не заметил", "негодовал"],2,"С большинством глаголов НЕ пишется раздельно."),
                    ("Укажите предложение с однородными членами.","Найдите однородные сказуемые.","Солнце поднялось и осветило долину.",["Солнце поднялось и осветило долину.","Когда пришёл вечер, стало прохладно.","Дом, который стоял у реки, был старым.","Если будет время, мы зайдём."],0,"Сказуемые поднялось и осветило относятся к одному подлежащему."),
                    ("Выберите верное написание приставки в слове: бе..крайний.","Вставьте согласную.","бескрайний",["з", "с", "ж", "ш"],1,"Перед глухим согласным в приставке на з/с пишется с."),
                    ("Укажите слово с суффиксом -чик-.","Выберите слово.","переводчик",["ключик", "переводчик", "домик", "листик"],1,"В слове переводчик после д пишется суффикс -чик-."),
                    ("Определите тип речи: «Сначала мы вышли к реке, затем перешли мост и поднялись на холм».","Какой тип речи представлен?","повествование",["Описание", "Рассуждение", "Повествование", "Определение"],2,"Последовательность действий характерна для повествования."),
                    ("Выберите верный вариант написания НЕ с причастием без зависимых слов.","Как пишется слово?","незаконченная работа",["не законченная работа", "незаконченная работа", "не-законченная работа", "незакончено работа"],1,"Полное причастие без зависимых слов обычно пишется с НЕ слитно."),
                    ("Укажите сложносочинённое предложение.","Найдите ССП.","Солнце село, и на небе появились звёзды.",["Солнце село, и на небе появились звёзды.","Когда стемнело, мы ушли.","Я знаю, что он придёт.","Уставший путник остановился."],0,"Части ССП соединены сочинительным союзом и."),
                    ("Выберите правильное ударение в слове.","Укажите нормативный вариант.","звонИт",["звОнит", "звонИт", "звОнитЬ", "звонИть"],1,"Нормативное ударение: звонИт."),
                    ("Какое слово является наречием?","Выберите часть речи.","внимательно",["внимательный", "внимание", "внимательно", "внимать"],2,"Внимательно отвечает на вопрос как? и является наречием."),
                    ("Выберите предложение с обращением.","Найдите обращение.","Ребята, начнём экскурсию.",["Ребята, начнём экскурсию.","Ребята начали экскурсию.","Мы встретили ребят.","Экскурсия была интересной."],0,"Слово ребята называет адресата речи и отделяется запятой."),
                    ("Укажите слово, в котором пишется НН.","Выберите правильное написание.","оловянный",["ветреный", "оловянный", "юный", "румяный"],1,"Оловянный — исключение, пишется с НН.")]
                let item = items[(number+v-1)%items.count]
                return variant(v, item.0, ["Внимательно определите языковое явление.",item.5], item.2, item.1, item.3, item.4, item.5, nil)
            case .history:
                let items: [(String,String,[String],Int,String)] = [
                    ("Какое событие произошло раньше остальных?","Выберите наиболее раннее событие.",["Отмена крепостного права", "Крещение Руси", "Полтавская битва", "Начало Первой мировой войны"],1,"Крещение Руси датируется 988 годом."),
                    ("С каким правителем связано проведение реформы государственного управления в начале XVIII века?","Выберите правителя.",["Иван III", "Пётр I", "Александр II", "Николай II"],1,"Пётр I провёл масштабные преобразования государственного управления."),
                    ("Что называют историческим источником?","Выберите определение.",["Только художественный роман", "Любой сохранившийся памятник прошлого, содержащий сведения о нём", "Только летопись", "Только археологическую карту"],1,"Исторические источники бывают письменными, вещественными, устными и другими."),
                    ("Какое понятие обозначает власть народа?","Выберите термин.",["Монархия", "Демократия", "Диктатура", "Олигархия"],1,"Демократия означает народовластие."),
                    ("Какой документ обычно устанавливает основные принципы государственного устройства?","Выберите документ.",["Конституция", "Частное письмо", "Газетная заметка", "Дневник путешественника"],0,"Конституция обладает высшей юридической силой и закрепляет основы государственного строя."),
                    ("Какое событие связано с 1812 годом?","Выберите историческое событие.",["Отечественная война", "Крымская война", "Первая мировая война", "Смутное время"],0,"В 1812 году произошла Отечественная война России против наполеоновской армии."),
                    ("Кто был первым русским царём?","Выберите правителя.",["Иван IV", "Пётр I", "Михаил Романов", "Александр I"],0,"Иван IV Грозный венчался на царство в 1547 году."),
                    ("С каким событием связан 1861 год?","Выберите событие.",["Отмена крепостного права", "Начало правления Романовых", "Крещение Руси", "Ледовое побоище"],0,"В 1861 году Александр II подписал манифест об отмене крепостного права."),
                    ("Как назывался высший орган сословного представительства в Московском государстве?","Выберите термин.",["Земский собор", "Сенат", "Государственная дума", "Вече министров"],0,"Земские соборы созывались для обсуждения важнейших государственных вопросов."),
                    ("Кто командовал русскими войсками в Бородинском сражении?","Выберите полководца.",["М. И. Кутузов", "А. В. Суворов", "М. И. Барклай-де-Толли", "Г. К. Жуков"],0,"Главнокомандующим русской армией в Бородинском сражении был М. И. Кутузов."),
                    ("Какой термин обозначает передачу власти по наследству?","Выберите понятие.",["Монархия", "Республика", "Федерация", "Автономия"],0,"В монархии верховная власть обычно передаётся по наследству."),
                    ("Какое событие произошло в 1945 году?","Выберите событие.",["Окончание Второй мировой войны", "Начало Первой мировой войны", "Крещение Руси", "Реформа 1861 года"],0,"В 1945 году завершилась Вторая мировая война."),
                    ("Как назывался период политических преобразований второй половины 1980-х годов в СССР?","Выберите термин.",["Перестройка", "Оттепель", "НЭП", "Коллективизация"],0,"Перестройка связана с реформами М. С. Горбачёва."),
                    ("Какой орган власти издавал указы в Российской империи при абсолютной монархии?","Выберите верное утверждение.",["Император", "Городская дума", "Земское собрание", "Суд присяжных"],0,"При абсолютной монархии верховная власть принадлежала императору.")]
                let item = items[(number+v-1)%items.count]
                return variant(v,item.0,["Определите ключевое понятие или факт.",item.4],item.3 == 1 ? item.2[1] : item.2[0],item.1,item.2,item.3,item.4,nil)
            case .social:
                let items: [(String,String,[String],Int,String)] = [
                    ("Что относится к факторам производства?","Выберите фактор производства.",["Труд", "Погода", "Праздник", "Реклама как событие"],0,"Труд, земля, капитал и предпринимательские способности — основные факторы производства."),
                    ("Какой орган принимает федеральные законы в России?","Выберите орган.",["Федеральное Собрание", "Судебная коллегия", "Прокуратура", "Центральный банк"],0,"Федеральное Собрание — парламент Российской Федерации."),
                    ("Как называется способность человека осознанно выбирать цели и действия?","Выберите понятие.",["Инстинкт", "Свобода", "Рефлекс", "Традиция"],1,"Свобода предполагает осознанный выбор и ответственность."),
                    ("Что является примером социальной нормы?","Выберите пример.",["Закон", "Температура воздуха", "Скорость света", "Гравитация"],0,"Социальные нормы регулируют поведение людей в обществе."),
                    ("Что обычно происходит с величиной спроса при повышении цены при прочих равных условиях?","Выберите верное утверждение.",["Увеличивается", "Уменьшается", "Всегда равна предложению", "Не зависит от цены"],1,"По закону спроса при прочих равных условиях рост цены обычно снижает величину спроса."),
                    ("Как называется доход владельца капитала?","Выберите экономический термин.",["Процент", "Рента", "Заработная плата", "Пособие"],0,"Доход на капитал обычно выступает в форме процента."),
                    ("Что является примером налога?","Выберите обязательный платёж.",["НДФЛ", "Добровольный подарок", "Чаевые", "Личная скидка"],0,"НДФЛ — налог на доходы физических лиц."),
                    ("Как называется конкуренция большого числа продавцов однородного товара?","Выберите модель рынка.",["Совершенная конкуренция", "Монополия", "Олигополия", "Монопсония"],0,"Совершенная конкуренция предполагает множество продавцов и однородный товар."),
                    ("Какой признак отличает семью как малую социальную группу?","Выберите признак.",["Общие быт и взаимная ответственность", "Только общий адрес", "Только одинаковая профессия", "Обязательное членство по закону"],0,"Семью характеризуют близкие отношения, общий быт и взаимная ответственность."),
                    ("Как называется способность человека усваивать социальный опыт?","Выберите понятие.",["Социализация", "Инфляция", "Конкуренция", "Урбанизация"],0,"Социализация — процесс усвоения норм, ценностей и социальных ролей."),
                    ("К какой ветви власти относится суд?","Выберите ветвь власти.",["Судебная", "Исполнительная", "Законодательная", "Муниципальная"],0,"Суды осуществляют судебную власть."),
                    ("Что является примером безработицы?","Выберите ситуацию.",["Человек ищет работу и готов приступить к ней", "Ученик выполняет домашнее задание", "Работник получил отпуск", "Предприниматель открыл магазин"],0,"Безработным считается трудоспособный человек без работы, который ищет её и готов приступить."),
                    ("Как называется устойчивое повышение общего уровня цен?","Выберите термин.",["Инфляция", "Дефляция", "Девальвация", "Конвертация"],0,"Инфляция — устойчивый рост общего уровня цен."),
                    ("Какой документ подтверждает основные права и обязанности работника и работодателя?","Выберите документ.",["Трудовой договор", "Рекламный буклет", "Личное письмо", "Чек из магазина"],0,"Трудовой договор фиксирует условия трудовых отношений.")]
                let item = items[(number+v-1)%items.count]
                return variant(v,item.0,["Вспомните определение и примените его к ситуации.",item.4],item.2[item.3],item.1,item.2,item.3,item.4,nil)
            case .english:
                let items: [(String,String,[String],Int,String)] = [
                    ("Choose the correct form: She ___ to school every day.","Choose the correct verb form.",["go", "goes", "going", "gone"],1,"With he/she/it in Present Simple, add -s or -es."),
                    ("Choose the correct article: I saw ___ interesting film yesterday.","Choose the article.",["a", "an", "the", "—"],1,"Use an before a vowel sound: an interesting film."),
                    ("Choose the correct preposition: We usually get up ___ seven.","Choose the preposition of time.",["in", "on", "at", "to"],2,"Use at with exact clock time."),
                    ("Complete the sentence: If it rains, we ___ at home.","Choose the correct First Conditional form.",["stay", "will stay", "stayed", "staying"],1,"First Conditional: if + Present Simple, will + infinitive."),
                    ("Choose the passive form: The windows ___ every week.","Choose Present Simple Passive.",["clean", "are cleaned", "cleaned", "are cleaning"],1,"Present Simple Passive is formed with am/is/are + past participle."),
                    ("Choose the correct form: They ___ TV when I called.","Choose Past Continuous.",["watched", "were watching", "are watching", "watch"],1,"Past Continuous describes an action in progress at a moment in the past."),
                    ("Choose the correct word: There are ___ apples in the basket.","Choose a quantifier.",["much", "many", "little", "anyone"],1,"Use many with countable plural nouns."),
                    ("Choose the correct comparative: This book is ___ than that one.","Choose the comparative adjective.",["interesting", "more interesting", "most interesting", "the interesting"],1,"Long adjectives usually form the comparative with more."),
                    ("Choose the correct pronoun: This is Anna. ___ is my friend.","Choose a subject pronoun.",["He", "She", "They", "It"],1,"She is used for a female person."),
                    ("Complete: I have lived here ___ 2020.","Choose the time preposition.",["for", "since", "during", "by"],1,"Since is used with the starting point of a period."),
                    ("Choose the correct modal verb: You ___ wear a seat belt.","Express obligation.",["must", "might", "would", "couldn’t"],0,"Must expresses strong obligation."),
                    ("Choose the correct question tag: You are ready, ___?","Choose the question tag.",["are you", "aren’t you", "do you", "don’t you"],1,"A positive statement takes a negative question tag."),
                    ("Choose the correct word: I am interested ___ science.","Choose the preposition.",["on", "at", "in", "for"],2,"The adjective interested is followed by in."),
                    ("Choose the correct reported speech: He said, ‘I am tired.’","Choose the reported form.",["He said he is tired.", "He said he was tired.", "He says he tired.", "He said I was tired."],1,"In standard backshift, Present Simple changes to Past Simple after a past reporting verb.")]
                let item = items[(number+v-1)%items.count]
                return variant(v,item.0,["Read the sentence and identify the grammar rule.",item.4],item.2[item.3],item.1,item.2,item.3,item.4,nil)
            }
        }
    }

    private static func variant(_ id: Int, _ prompt: String, _ solution: [String], _ answer: String, _ quiz: String, _ options: [String], _ correct: Int, _ explanation: String, _ diagram: String?) -> ExamTaskVariant {
        ExamTaskVariant(id: id, prompt: prompt, solution: solution, answer: answer, quiz: quiz, options: options, correct: correct, explanation: explanation, diagram: diagram)
    }

    private static func task(_ id: String, _ number: Int, _ title: String, _ skill: String, _ example: String, _ solution: [String], _ answer: String, _ quiz: String, _ options: [String], _ correct: Int, _ explanation: String) -> ExamTaskCard {
        ExamTaskCard(id: id, number: number, title: title, skill: skill, example: example, solution: solution, answer: answer, quiz: quiz, options: options, correct: correct, explanation: explanation, variants: [])
    }
}

struct ExamTaskCatalogView: View {
    let subject: StudySubject
    let kind: String

    private var exam: ExamKind { kind == "ОГЭ" ? .oge : .ege }
    private var tasks: [ExamTaskCard] { ExamTaskLibrary.tasks(subject: subject, kind: exam) }
    @State private var cardsAppeared = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if subject == .russian {
                    NavigationLink { RussianWritingTemplatesView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "text.book.closed.fill")
                                .font(.title2).foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(Color.red.gradient, in: RoundedRectangle(cornerRadius: 13))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Шаблоны сочинений")
                                    .font(.headline).foregroundStyle(.primary)
                                Text("ОГЭ · итоговое сочинение · ЕГЭ · пошаговая структура")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }
                NavigationLink { ExamSecondPartGuideView(subject: subject, kind: exam) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "text.alignleft")
                            .font(.title2).foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(subject.color.gradient, in: RoundedRectangle(cornerRadius: 13))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Разбор сложных ответов")
                                .font(.headline).foregroundStyle(.primary)
                            Text("Пошаговые образцы для развёрнутых заданий")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .formulaCard()
                }
                .buttonStyle(PressScaleButtonStyle())

                Text("Все позиции КИМ · 2027 · \(tasks.count) заданий")
                    .font(.title3.bold())
                Text("Для каждой позиции есть пять учебных вариантов с условием, разбором и ответом. Это авторские тренировочные аналоги, а не дословные тексты ФИПИ. Номера позиций и границы экзаменационных разделов сверяются с материалами ФИПИ-2027. Для точного оригинального задания открой официальный банк по предмету и выбери нужную линию: внутренний ID карточки банка не равен номеру КИМ.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .formulaCard()
                ForEach(tasks.indices, id: \.self) { index in
                    let task = tasks[index]
                    NavigationLink {
                        ExamTaskDetailView(subject: subject, kind: exam, task: task)
                    } label: {
                        HStack(spacing: 12) {
                            Text(task.displayNumber ?? "\(task.number)").font(.title2.bold()).foregroundStyle(subject.color).frame(width: 52)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(task.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text(task.skill).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .opacity(cardsAppeared ? 1 : 0)
                    .offset(y: cardsAppeared ? 0 : 16)
                    .animation(.spring(response: 0.48, dampingFraction: 0.78).delay(Double(index) * 0.045), value: cardsAppeared)
                }
                Text("Официальные источники") .font(.headline).padding(.top, 4)
                StudyWebLinkRow(link: StudyWebLink(title: "Навигатор ФИПИ · \(exam.rawValue)", subtitle: "Теория и рекомендации по темам предмета", url: exam.navigatorURL))
                StudyWebLinkRow(link: StudyWebLink(title: "Открытый банк ФИПИ · \(subject.title) · \(exam.rawValue)", subtitle: "Банк по предмету; отфильтруй задания по линии КИМ и теме", url: exam.bankURL(for: subject)))
                StudyWebLinkRow(link: StudyWebLink(title: "Демоверсия и спецификация · 2027", subtitle: "Проверь актуальную структуру и номера заданий", url: exam.demoURL))
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("\(subject.title) · \(exam.rawValue)")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { cardsAppeared = true }
    }
}

private struct ExamSecondPartGuideView: View {
    private struct GuideStep: Identifiable {
        let id: Int
        let title: String
        let detail: String
    }

    let subject: StudySubject
    let kind: ExamKind

    private var condition: String {
        switch subject {
        case .physics:
            return "Тело массой 2 кг движется по горизонтальной поверхности из состояния покоя. На него действует горизонтальная сила 10 Н, сила трения равна 2 Н. Тело прошло 4 м. Найдите скорость тела в конце пути."
        case .math:
            if kind == .oge {
                return "В равнобедренном треугольнике ABC AB = AC. Точка D — середина основания BC. Докажите, что AD ⟂ BC."
            }
            return "При каких значениях параметра a уравнение |x − 1| + |x − a| = 4 имеет ровно два различных решения?"
        case .history:
            return "Подтвердите двумя аргументами тезис: реформы Петра I способствовали укреплению централизованного государства."
        case .social:
            return "Объясните три положительные функции конкуренции в рыночной экономике. Для каждой функции приведите отдельное пояснение."
        case .english:
            if kind == .oge {
                return "You have received an email from your English-speaking pen-friend. Write a reply (100–120 words): answer all three questions from the email, ask your friend three questions about the topic, and use an appropriate informal style."
            }
            return "You are doing a project on students’ free-time activities. Study the table or chart supplied in the task, select and report the relevant facts, make comparisons, identify a possible problem and suggest a solution, then express your opinion. This is a practice outline, not an actual FIPI chart task."
        case .russian:
            return "Работа с исходным текстом: сформулируйте проблему, передайте позицию автора, прокомментируйте её двумя примерами и объясните смысловую связь между ними."
        }
    }

    private var steps: [GuideStep] {
        switch subject {
        case .physics:
            return [
                .init(id: 1, title: "Запишите данные и переведите в СИ", detail: "Дано: m = 2 кг; F = 10 Н; Fтр = 2 Н; s = 4 м; v₀ = 0. Все величины уже выражены в единицах СИ."),
                .init(id: 2, title: "Найдите равнодействующую силу", detail: "На тело действуют сила тяги и сила трения в противоположных направлениях. Fрез = F − Fтр = 10 − 2 = 8 Н."),
                .init(id: 3, title: "Вычислите ускорение", detail: "По второму закону Ньютона: Fрез = ma. Следовательно, a = Fрез/m = 8/2 = 4 м/с²."),
                .init(id: 4, title: "Свяжите ускорение, путь и скорость", detail: "Для равноускоренного движения v² − v₀² = 2as. Подставляем: v² = 2 · 4 · 4 = 32."),
                .init(id: 5, title: "Запишите ответ с единицей", detail: "v = √32 = 4√2 ≈ 5,66 м/с. Проверка: под корнем м²/с², после извлечения корня получаем м/с."),
            ]
        case .math:
            if kind == .oge {
                return [
                    .init(id: 1, title: "Зафиксируйте равные стороны", detail: "По условию AB = AC. Треугольник ABC равнобедренный с основанием BC."),
                    .init(id: 2, title: "Используйте свойство середины", detail: "Так как D — середина BC, то BD = DC."),
                    .init(id: 3, title: "Сравните треугольники", detail: "В треугольниках ABD и ACD: AB = AC, BD = DC, AD — общая сторона. Следовательно, треугольники равны по трём сторонам."),
                    .init(id: 4, title: "Сравните углы при точке D", detail: "Из равенства треугольников следует ∠ADB = ∠ADC. Эти углы смежные, так как точки B, D и C лежат на одной прямой."),
                    .init(id: 5, title: "Сделайте вывод", detail: "Сумма смежных углов равна 180°. Равные смежные углы равны по 90°, поэтому AD ⟂ BC. Что и требовалось доказать."),
                ]
            }
            return [
                .init(id: 1, title: "Поймите геометрический смысл", detail: "Выражение |x − 1| + |x − a| — сумма расстояний от точки x до двух точек 1 и a на числовой прямой."),
                .init(id: 2, title: "Найдите минимум выражения", detail: "Минимальная сумма расстояний равна расстоянию между точками: |a − 1|. Этот минимум достигается на всём отрезке между 1 и a."),
                .init(id: 3, title: "Разберите число пересечений", detail: "График суммы расстояний имеет горизонтальную нижнюю часть на отрезке [min(1,a); max(1,a)] и две возрастающие по модулю ветви. Горизонтальная прямая y = 4 пересекает обе внешние ветви ровно по одному разу, когда 4 > |a − 1|."),
                .init(id: 4, title: "Исключите границу", detail: "При 4 = |a − 1| уравнение имеет целый отрезок решений, а не ровно два. При 4 < |a − 1| решений нет. Поэтому неравенство должно быть строгим."),
                .init(id: 5, title: "Решите неравенство для параметра", detail: "|a − 1| < 4 ⇔ −4 < a − 1 < 4 ⇔ −3 < a < 5. Ответ: a ∈ (−3; 5)."),
            ]
        case .history:
            return [
                .init(id: 1, title: "Сформулируйте первый аргумент", detail: "В 1711 году был учреждён Правительствующий сенат. Он стал высшим органом управления и должен был обеспечивать работу государственных учреждений, в том числе в отсутствие Петра I."),
                .init(id: 2, title: "Объясните его значение", detail: "Создание Сената усиливало систему центрального управления: важные административные решения и надзор концентрировались в общегосударственном органе."),
                .init(id: 3, title: "Приведите второй аргумент", detail: "В 1722 году была введена Табель о рангах, упорядочившая военную, гражданскую и придворную службу по классам."),
                .init(id: 4, title: "Объясните второй аргумент", detail: "Табель создавала единую систему служебного продвижения и укрепляла государственный аппарат, связывая положение служащих с государственной службой."),
                .init(id: 5, title: "Сделайте вывод", detail: "Оба примера показывают укрепление центральных органов управления и упорядочение службы. В ответе на экзамене каждый аргумент должен быть отдельным, исторически точным и непосредственно связанным с тезисом."),
            ]
        case .social:
            return [
                .init(id: 1, title: "Функция 1 — снижение издержек", detail: "Конкуренция побуждает производителей эффективнее использовать ресурсы и совершенствовать организацию производства. Это может снижать себестоимость продукции."),
                .init(id: 2, title: "Функция 2 — качество и выбор", detail: "Чтобы привлечь покупателей, фирмы улучшают свойства товаров и обслуживание. Покупатель получает возможность выбирать между предложениями разных продавцов."),
                .init(id: 3, title: "Функция 3 — развитие и нововведения", detail: "Стремление выделиться среди соперников стимулирует внедрение новых технологий, товаров и способов обслуживания."),
                .init(id: 4, title: "Проверьте полноту ответа", detail: "В развёрнутом ответе нужно не просто перечислить три названия. Каждую функцию раскрой отдельным пояснением и не повторяй одну и ту же мысль разными словами."),
            ]
        case .english:
            if kind == .oge {
                return [
                    .init(id: 1, title: "Обращение и реакция на письмо", detail: "Начни с Dear …, поблагодари друга за письмо и коротко отреагируй на его новости: Thanks for your email. It was great to hear from you."),
                    .init(id: 2, title: "Ответь на три вопроса", detail: "Дай полный и точный ответ на каждый вопрос друга. Не объединяй несколько вопросов в одну неопределённую фразу."),
                    .init(id: 3, title: "Задай свои три вопроса", detail: "Задай три естественных вопроса по теме письма, чтобы продолжить переписку."),
                    .init(id: 4, title: "Заверши письмо", detail: "Добавь фразу о будущих контактах, завершающую формулу и подпись только именем: Write back soon. Best wishes, Alex."),
                    .init(id: 5, title: "Проверь объём и оформление", detail: "Ориентир ОГЭ — 100–120 слов. Проверь обращение, ответы, собственные вопросы, заключительную фразу, подпись, грамматику и орфографию."),
                ]
            }
            return [
                .init(id: 1, title: "Identify the project and introduce the data", detail: "Briefly introduce the project topic and say what the table or chart illustrates. Do not copy the task wording."),
                .init(id: 2, title: "Select and report the key facts", detail: "Choose relevant figures from the supplied data. Report exact values and name the categories they refer to."),
                .init(id: 3, title: "Make comparisons", detail: "Compare two or more categories using the actual numbers. Use clear linking language such as whereas, while, compared with and the highest/lowest."),
                .init(id: 4, title: "Point out a problem and suggest a solution", detail: "Describe one problem connected with the project topic and offer a realistic solution. Explain the connection between them."),
                .init(id: 5, title: "Give your opinion and conclude", detail: "State your view clearly, support it briefly and finish with a conclusion. Check the required word limit, paragraphing and consistency of British or American spelling."),
            ]
        case .russian:
            return [
                .init(id: 1, title: "Проблема и позиция автора", detail: "Сформулируйте проблему исходного текста и объясните, как автор отвечает на поставленный вопрос."),
                .init(id: 2, title: "Первый пример и пояснение", detail: "Выберите конкретную ситуацию из текста и поясните, что она показывает относительно проблемы."),
                .init(id: 3, title: "Второй пример и пояснение", detail: "Приведите другой пример и объясните его роль в раскрытии авторской позиции."),
                .init(id: 4, title: "Смысловая связь", detail: "Назовите отношение между примерами (сопоставление, противопоставление, причина и следствие, дополнение) и объясните его."),
                .init(id: 5, title: "Собственная позиция", detail: "Выразите своё отношение и аргументируйте его. Не подменяйте комментарий пересказом текста."),
            ]
        }
    }

    private var guideTitle: String {
        switch subject {
        case .physics: "Физика · развёрнутая задача"
        case .math: "Математика · параметр"
        case .history: "История · два аргумента"
        case .social: "Обществознание · развёрнутый ответ"
        case .english: "English · written response"
        case .russian: "Русский язык · сочинение"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Учебный образец · не копия задания КИМ")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text("Условие")
                        .font(.headline)
                    Text(condition).font(.body).fixedSize(horizontal: false, vertical: true)
                }
                .formulaCard()

                VStack(alignment: .leading, spacing: 12) {
                    Text("Решение по шагам").font(.title3.bold())
                    ForEach(steps) { step in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .top, spacing: 9) {
                                Text("\(step.id)")
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(.white)
                                    .frame(width: 28, height: 28)
                                    .background(subject.color.gradient, in: Circle())
                                Text(step.title).font(.headline)
                            }
                            Text(step.detail).font(.body).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(13)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
                    }
                }
                .formulaCard()

                StudyWebLinkRow(link: StudyWebLink(title: "Спецификация и демоверсия ФИПИ · 2027", subtitle: "Сверь точную формулировку, критерии и объём ответа", url: kind.demoURL))
                StudyWebLinkRow(link: StudyWebLink(title: "Открытый банк ФИПИ", subtitle: "Практикуйся на официальных заданиях", url: kind.bankURL(for: subject)))
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle(guideTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ExamTaskDetailView: View {
    let subject: StudySubject
    let kind: ExamKind
    let task: ExamTaskCard
    @State private var selected = -1
    @State private var checked = false
    @State private var selectedVariantIndex = 0

    private var activeVariant: ExamTaskVariant? {
        guard task.variants.indices.contains(selectedVariantIndex) else { return task.variants.first }
        return task.variants[selectedVariantIndex]
    }
    private var isCorrect: Bool { selected == (activeVariant?.correct ?? -1) }

    private var videoSearchQuery: String {
        let query = "разбор \(kind.rawValue) \(subject.title) \(task.title) \(task.skill) 2027"
        return query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
    }

    private var conditionCard: some View {
        Group {
            if let variant = activeVariant {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Условие", systemImage: "doc.text")
                        .font(.headline)
                    Text(variant.prompt).fixedSize(horizontal: false, vertical: true)
                    if let diagram = variant.diagram, !diagram.isEmpty {
                        Text(diagram)
                            .font(.system(.body, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                    Text("Авторский тренировочный пример · не копия КИМ")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .formulaCard()
            }
        }
    }

    private var solutionCard: some View {
        Group {
            if let variant = activeVariant {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Решение по шагам", systemImage: "list.number")
                        .font(.headline)
                    ForEach(Array(variant.solution.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .top, spacing: 9) {
                            Text("\(index + 1).")
                                .font(.callout.weight(.bold)).foregroundStyle(subject.color)
                                .frame(width: 22, alignment: .leading)
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text("Ответ: \(variant.answer)")
                        .font(.headline).foregroundStyle(.green).padding(.top, 3)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .formulaCard()
            }
        }
    }

    private var quizCard: some View {
        Group {
            if let variant = activeVariant, !variant.options.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Отдельный мини-тест по теме").font(.headline)
                    Text(variant.quiz).font(.body.weight(.medium))
                    ForEach(Array(variant.options.enumerated()), id: \.offset) { index, option in
                        Button {
                            if !checked { withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) { selected = index } }
                        } label: {
                            HStack {
                                Text(option).foregroundStyle(.primary)
                                Spacer()
                                if selected == index { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint) }
                            }
                            .padding(10)
                            .background(selected == index ? subject.color.opacity(0.13) : Color.secondary.opacity(0.07))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .disabled(checked)
                    }
                    Button(checked ? "Попробовать ещё раз" : "Проверить ответ") {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                            if checked { selected = -1; checked = false } else { checked = true }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected < 0 && !checked)
                    if checked {
                        Label(isCorrect ? "Верно" : "Разберём ошибку", systemImage: isCorrect ? "checkmark.circle.fill" : "info.circle.fill")
                            .symbolEffect(.bounce, value: checked)
                            .foregroundStyle(isCorrect ? .green : .orange)
                        Text(variant.explanation).font(.callout)
                        Text("Правильный ответ: \(variant.options[variant.correct])")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .formulaCard()
            }
        }
    }

    private var officialPositionNotice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Официальная позиция · условие не подменено", systemImage: "checkmark.seal")
                .font(.headline).foregroundStyle(.green)
            Text("Для этой позиции в текущем архиве нет проверенного полного условия КИМ. Поэтому здесь не показывается случайная задача по другой теме. Открой официальный банк ФИПИ, найди модель по теме и проверяемому умению из спецификации и сверь формат ответа. Номер позиции в КИМ не обязательно совпадает с номером карточки в банке.")
                .font(.body).fixedSize(horizontal: false, vertical: true)
            Text("Когда локальная формулировка и критерии будут сверены с документами ФИПИ, они смогут быть добавлены сюда отдельной карточкой.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formulaCard()
    }

    private var linksBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Официальные материалы").font(.headline)
            StudyWebLinkRow(link: StudyWebLink(title: "Открыть банк ФИПИ · \(subject.title) · \(task.displayNumber ?? "№\(task.number)")", subtitle: "Откроется банк по предмету. Найди соответствующую линию КИМ; внутренний ID карточки банка может отличаться от номера КИМ.", url: kind.bankURL(for: subject)))
            StudyWebLinkRow(link: StudyWebLink(title: "Демоверсия и спецификация · 2027", subtitle: "Проверить тип, нумерацию и критерии оценивания", url: kind.demoURL))
            if activeVariant != nil {
                StudyWebLinkRow(link: StudyWebLink(title: "Поиск видеоразбора", subtitle: "Поиск по предмету и учебной теме карточки", url: "https://www.youtube.com/results?search_query=\(videoSearchQuery)"))
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(task.title).font(.title2.bold())
                    Text("Задание \(task.displayNumber ?? "№\(task.number)") · \(task.skill)")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text("Позиция КИМ: \(task.displayNumber ?? "№\(task.number)"). Внутренний ID карточки банка ФИПИ может отличаться.")
                        .font(.caption).foregroundStyle(.secondary)
                    if activeVariant != nil {
                        Text("Авторский тренировочный пример. Это не копия задания КИМ.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .formulaCard()
                if task.variants.count > 1 {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Выбери вариант задания").font(.headline)
                        Picker("Вариант", selection: $selectedVariantIndex) {
                            ForEach(task.variants.indices, id: \.self) { index in
                                Text("Вариант \(index + 1)").tag(index)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: selectedVariantIndex) { _, _ in
                            selected = -1
                            checked = false
                        }
                    }
                    .formulaCard()
                }
                if activeVariant != nil {
                    conditionCard
                    solutionCard
                    quizCard
                } else {
                    officialPositionNotice
                }
                linksBlock
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Задание \(task.displayNumber ?? "№\(task.number)")")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Конспекты истории из имеющейся библиотеки приложения

struct HistoryConspectusView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Тематические конспекты по классам")
                    .font(.title2.bold())
                Text("В загруженных архивах не было файлов школьных учебников истории. Поэтому здесь собраны темы, уже имеющиеся в приложении; они не обозначаются как пересказ конкретных параграфов учебника.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .formulaCard()
                ForEach(7...11, id: \.self) { grade in
                    if let course = StudyLibrary.course(.history, grade: grade) {
                        NavigationLink { TopicListView(subject: .history, grade: grade) } label: {
                            HStack(spacing: 12) {
                                Text("\(grade)").font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(.brown).frame(width: 40)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(grade) класс").font(.headline).foregroundStyle(.primary)
                                    Text("\(course.topics.count) тем в библиотеке").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                            .formulaCard()
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                }
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("История · конспекты")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Задания ЕГЭ по математике: базовый и профильный уровни

struct MathExamTask: Identifiable {
    let number: Int
    let title: String
    let example: String
    let steps: [String]
    let answer: String
    let question: String
    let options: [String]
    let correctIndex: Int
    let explain: String
    var id: String { "math-\(number)-\(title)" }
}

enum MathExamLevel: String, CaseIterable, Identifiable {
    case base, profile
    var id: String { rawValue }
    var title: String { self == .base ? "Базовый уровень" : "Профильный уровень" }
    var tasks: [MathExamTask] { self == .base ? MathExamTaskData.base : MathExamTaskData.profile }
}

private enum MathExamTaskData {
    static let base: [MathExamTask] = [
        t(1, "Простейшие текстовые задачи", "Товар стоил 2400 рублей. После скидки 25% найдите новую цену.", ["25% от 2400: 2400 × 0,25 = 600.", "Вычтем скидку: 2400 − 600 = 1800."], "1800 рублей", "Цена 1000 рублей уменьшилась на 10%. Какова новая цена?", ["900", "990", "100", "1100"], 0, "10% от 1000 — это 100. Новая цена: 1000 − 100 = 900."),
        t(2, "Размеры и единицы измерения", "Переведите 3,5 часа в минуты.", ["В одном часе 60 минут.", "3,5 × 60 = 210 минут."], "210 минут", "Сколько минут составляют 2,4 часа?", ["124", "140", "144", "240"], 2, "2,4 × 60 = 144 минуты."),
        t(3, "Чтение графиков и диаграмм", "По графику видно, что за 4 часа пройдено 180 км. Найдите среднюю скорость.", ["Средняя скорость равна пути, делённому на время.", "180 : 4 = 45 км/ч."], "45 км/ч", "За 3 часа автомобиль прошёл 210 км. Какова средняя скорость?", ["60", "65", "70", "75"], 2, "210 : 3 = 70 км/ч."),
        t(4, "Преобразования выражений и формулы", "Упростите выражение 2(x + 3) − x.", ["Раскроем скобки: 2x + 6 − x.", "Приведём подобные: x + 6."], "x + 6", "При a = 3 найдите (a + 2)² − a².", ["10", "12", "16", "25"], 2, "(3 + 2)² − 3² = 25 − 9 = 16."),
        t(5, "Начала теории вероятностей", "В коробке 4 красных и 6 синих шаров. Найдите вероятность достать красный шар.", ["Всего шаров: 4 + 6 = 10.", "Благоприятных исходов 4, поэтому P = 4/10 = 0,4."], "0,4", "В мешке 3 белых и 7 чёрных фишек. Какова вероятность выбрать белую?", ["0,3", "0,7", "3", "0,1"], 0, "Всего 10 фишек, белых 3. Вероятность равна 3/10 = 0,3."),
        t(6, "Выбор оптимального варианта", "Пакет из 6 билетов стоит 540 рублей, а пакет из 4 — 400 рублей. Сравните цену одного билета.", ["Первый вариант: 540 : 6 = 90 рублей.", "Второй вариант: 400 : 4 = 100 рублей.", "Выгоднее первый вариант."], "Пакет из 6 билетов", "8 одинаковых предметов стоят 560 рублей, а 5 — 375 рублей. Где цена одного предмета ниже?", ["В наборе из 8", "В наборе из 5", "Одинакова", "Недостаточно данных"], 0, "560 : 8 = 70 рублей; 375 : 5 = 75 рублей. Выгоднее набор из 8."),
        t(7, "Анализ графиков и диаграмм", "Для функции y = 2x + 3 найдите y при x = 4.", ["Подставим x = 4: y = 2 × 4 + 3.", "Получаем y = 11."], "11", "Для функции y = 3x − 2 найдите y при x = 5.", ["8", "13", "15", "17"], 1, "3 × 5 − 2 = 13."),
        t(8, "Анализ утверждений", "Проверьте утверждение: сумма чётного и нечётного числа всегда нечётная.", ["Чётное число делится на 2 без остатка.", "При прибавлении нечётного числа результат не делится на 2 без остатка.", "Утверждение верно."], "Верно", "Какое утверждение верно для любого целого n?", ["2n — нечётное", "2n + 1 — чётное", "2n + 1 — нечётное", "n всегда положительно"], 2, "2n — чётное число, поэтому 2n + 1 нечётно."),
        t(9, "Задачи на квадратной решётке", "Прямоугольник на клетчатой бумаге имеет стороны 5 и 3 клетки. Найдите площадь.", ["Площадь прямоугольника равна произведению сторон.", "5 × 3 = 15 квадратных клеток."], "15", "Прямоугольник занимает 6 клеток по горизонтали и 2 по вертикали. Сколько клеток внутри?", ["8", "12", "14", "16"], 1, "Площадь равна 6 × 2 = 12 клеток."),
        t(10, "Прикладная геометрия", "Найдите периметр прямоугольника со сторонами 5 см и 8 см.", ["Периметр: P = 2(a + b).", "P = 2(5 + 8) = 26 см."], "26 см", "Найдите периметр прямоугольника со сторонами 4 см и 9 см.", ["13", "18", "26", "36"], 2, "P = 2 × (4 + 9) = 26 см."),
        t(11, "Прикладная стереометрия", "Прямоугольная коробка имеет размеры 2 см, 3 см и 5 см. Найдите её объём.", ["Объём прямоугольного параллелепипеда V = abc.", "V = 2 × 3 × 5 = 30 см³."], "30 см³", "Коробка имеет размеры 2 × 4 × 3 см. Чему равен объём?", ["9", "12", "18", "24"], 3, "V = 2 × 4 × 3 = 24 см³."),
        t(12, "Планиметрия", "Найдите площадь треугольника с основанием 10 см и высотой 6 см.", ["Площадь треугольника S = ah/2.", "S = 10 × 6 / 2 = 30 см²."], "30 см²", "Основание треугольника 8 см, высота 5 см. Найдите площадь.", ["13", "20", "40", "80"], 1, "S = 8 × 5 / 2 = 20 см²."),
        t(13, "Задачи по стереометрии", "Основание прямой призмы имеет площадь 6 см², высота призмы 4 см. Найдите объём.", ["Объём призмы равен площади основания, умноженной на высоту.", "V = 6 × 4 = 24 см³."], "24 см³", "У куба ребро 2 см. Найдите объём.", ["6", "8", "12", "16"], 1, "V = 2³ = 8 см³."),
        t(14, "Вычисления", "Вычислите (7 × 8 − 12) : 2.", ["Сначала умножение: 7 × 8 = 56.", "Вычитание: 56 − 12 = 44.", "Деление: 44 : 2 = 22."], "22", "Вычислите (36 + 12) : 4.", ["10", "12", "14", "16"], 1, "Сначала 36 + 12 = 48, затем 48 : 4 = 12."),
        t(15, "Проценты в текстовых задачах", "Найдите 15% от 360.", ["15% = 0,15.", "360 × 0,15 = 54."], "54", "Найдите 20% от 250.", ["25", "40", "50", "80"], 2, "250 × 0,2 = 50."),
        t(16, "Вычисления и преобразования", "Вычислите 3/4 + 1/8.", ["Общий знаменатель — 8.", "3/4 = 6/8; 6/8 + 1/8 = 7/8."], "7/8", "Вычислите 1/2 + 1/6.", ["1/3", "2/3", "3/8", "1"], 1, "1/2 = 3/6; 3/6 + 1/6 = 4/6 = 2/3."),
        t(17, "Простейшие уравнения", "Решите уравнение 4x − 9 = 15.", ["Прибавим 9: 4x = 24.", "Разделим на 4: x = 6."], "6", "Решите 3x + 5 = 20.", ["3", "5", "7", "15"], 1, "3x = 15, значит x = 5."),
        t(18, "Неравенства", "Решите неравенство 3x − 6 > 9.", ["Прибавим 6: 3x > 15.", "Разделим на 3: x > 5."], "x > 5", "Решите 2x + 1 > 7.", ["x > 2", "x > 3", "x < 3", "x > 4"], 1, "2x > 6, следовательно x > 3."),
        t(19, "Числа и их свойства", "Найдите наименьшее трёхзначное число, кратное 12.", ["100 : 12 = 8 с остатком 4.", "Следующее целое кратное: 12 × 9 = 108."], "108", "Какое наименьшее натуральное число делится и на 4, и на 6?", ["8", "10", "12", "24"], 2, "Наименьшее общее кратное чисел 4 и 6 равно 12."),
        t(20, "Текстовые задачи", "Автомобиль ехал со скоростью 60 км/ч в течение 2,5 часа. Найдите путь.", ["Путь s = vt.", "s = 60 × 2,5 = 150 км."], "150 км", "Поезд двигался со скоростью 80 км/ч в течение 3 часов. Какой путь он прошёл?", ["160", "200", "240", "300"], 2, "s = 80 × 3 = 240 км."),
        t(21, "Задачи на смекалку", "Найдите наименьшее целое число от 10 до 20, которое делится и на 3, и на 4.", ["Число должно делиться на НОК(3, 4) = 12.", "В указанном промежутке подходит 12."], "12", "Какое наименьшее число больше 20 делится и на 5, и на 6?", ["24", "25", "30", "36"], 2, "Наименьшее общее кратное 5 и 6 равно 30; это ближайшее общее кратное больше 20.")
    ]

    static let profile: [MathExamTask] = [
        t(1, "Планиметрия", "Прямоугольный треугольник имеет катеты 6 см и 8 см. Найдите его площадь.", ["Площадь прямоугольного треугольника равна половине произведения катетов.", "S = 6 × 8 / 2 = 24 см²."], "24 см²", "Катеты прямоугольного треугольника равны 5 и 12. Найдите площадь.", ["17", "30", "60", "120"], 1, "S = 5 × 12 / 2 = 30."),
        t(2, "Векторы", "Даны векторы a = (2; −3) и b = (1; 5). Найдите a + b.", ["Складываем соответствующие координаты.", "(2 + 1; −3 + 5) = (3; 2)."], "(3; 2)", "Найдите сумму векторов (4; 1) и (−2; 3).", ["(2; 4)", "(6; −2)", "(−8; 3)", "(2; −4)"], 0, "(4 − 2; 1 + 3) = (2; 4)."),
        t(3, "Стереометрия", "Найдите объём куба с ребром 3 см.", ["Объём куба V = a³.", "V = 3³ = 27 см³."], "27 см³", "Найдите объём куба с ребром 2 см.", ["4", "6", "8", "12"], 2, "2³ = 8."),
        t(4, "Классическая вероятность", "В коробке 3 зелёных и 5 жёлтых шаров. Найдите вероятность достать зелёный шар.", ["Всего 3 + 5 = 8 шаров.", "Благоприятных исходов 3, поэтому P = 3/8."], "3/8", "В мешке 2 белых и 6 чёрных фишек. Найдите вероятность выбрать белую.", ["1/8", "1/4", "1/3", "3/4"], 1, "2 из 8 фишек белые: 2/8 = 1/4."),
        t(5, "Вероятности сложных событий", "События A и B независимы: P(A) = 0,2; P(B) = 0,5. Найдите вероятность наступления хотя бы одного из них.", ["Вероятность, что не наступит ни одно: (1 − 0,2)(1 − 0,5) = 0,4.", "Вероятность хотя бы одного: 1 − 0,4 = 0,6."], "0,6", "Независимые события имеют вероятности 0,4 и 0,5. Найдите вероятность хотя бы одного события.", ["0,2", "0,5", "0,7", "0,9"], 2, "P(хотя бы одно) = 1 − (1 − 0,4)(1 − 0,5) = 1 − 0,3 = 0,7."),
        t(6, "Простейшие уравнения", "Решите уравнение 5x − 4 = 21.", ["Прибавим 4: 5x = 25.", "Разделим на 5: x = 5."], "5", "Решите 7x + 2 = 30.", ["2", "3", "4", "5"], 2, "7x = 28, поэтому x = 4."),
        t(7, "Вычисления и преобразования", "Вычислите √81 + 2³.", ["√81 = 9.", "2³ = 8; 9 + 8 = 17."], "17", "Вычислите √64 + 3².", ["15", "17", "19", "21"], 1, "√64 = 8, 3² = 9, сумма равна 17."),
        t(8, "Производная и её применение", "Найдите значение производной f(x) = x² + 3x при x = 2.", ["f′(x) = 2x + 3.", "f′(2) = 4 + 3 = 7."], "7", "Для f(x) = x² − 4x найдите f′(3).", ["0", "2", "3", "6"], 1, "f′(x) = 2x − 4; f′(3) = 6 − 4 = 2."),
        t(9, "Задачи с прикладным содержанием", "Расстояние вычисляется по формуле s = vt. Найдите путь при v = 72 км/ч и t = 1,5 ч.", ["Подставим значения: s = 72 × 1,5.", "Получаем 108 км."], "108 км", "По формуле s = vt найдите путь при v = 60 км/ч и t = 2 ч.", ["30", "60", "120", "180"], 2, "s = 60 × 2 = 120 км."),
        t(10, "Текстовые задачи", "Три одинаковых насоса наполняют резервуар за 4 часа. За сколько часов наполнят его два таких насоса при одинаковой производительности?", ["Работа составляет 3 × 4 = 12 насосо-часов.", "Два насоса выполнят её за 12 : 2 = 6 часов."], "6 часов", "Четыре одинаковых рабочих выполняют работу за 3 дня. За сколько дней её выполнят 2 рабочих той же производительности?", ["4", "5", "6", "8"], 2, "Объём работы 4 × 3 = 12 человеко-дней; 12 : 2 = 6 дней."),
        t(11, "Графики функций", "Для функции y = 3x − 2 найдите y при x = 4.", ["Подставим x = 4.", "y = 3 × 4 − 2 = 10."], "10", "Для y = 2x + 1 найдите y при x = 5.", ["9", "10", "11", "12"], 2, "2 × 5 + 1 = 11."),
        t(12, "Наибольшее и наименьшее значения функции", "Найдите наименьшее значение f(x) = x² − 6x + 10 на отрезке [0; 5].", ["Вершина параболы имеет абсциссу x = −b/(2a) = 3.", "Точка 3 принадлежит отрезку; f(3) = 9 − 18 + 10 = 1.", "На концах: f(0) = 10, f(5) = 5. Минимум равен 1."], "1", "Найдите наименьшее значение x² − 4x + 8 на отрезке [0; 4].", ["2", "3", "4", "8"], 2, "Вершина при x = 2; значение 4 − 8 + 8 = 4."),
        t(13, "Уравнения", "Решите x² − 7x + 12 = 0.", ["Подберём разложение: (x − 3)(x − 4) = 0.", "Корни: x = 3 и x = 4."], "3; 4", "Решите x² − 5x + 6 = 0.", ["1 и 6", "2 и 3", "−2 и −3", "1 и 5"], 1, "(x − 2)(x − 3) = 0, поэтому корни 2 и 3."),
        t(14, "Стереометрическая задача", "Найдите объём куба с ребром 4 см.", ["Объём куба V = a³.", "V = 4³ = 64 см³."], "64 см³", "Найдите объём куба с ребром 5 см.", ["25", "75", "100", "125"], 3, "5³ = 125."),
        t(15, "Неравенства", "Решите неравенство (x − 1)(x − 5) > 0.", ["Нули множителей: x = 1 и x = 5.", "Произведение положительно вне промежутка между корнями.", "Ответ: x < 1 или x > 5."], "(−∞; 1) ∪ (5; +∞)", "Решите (x − 2)(x − 6) > 0.", ["2 < x < 6", "x < 2 или x > 6", "x > 2", "x < 6"], 1, "При положительном старшем коэффициенте произведение положительно вне корней: x < 2 или x > 6."),
        t(16, "Экономическая задача", "Сумма 20 000 рублей увеличилась на 5%. Найдите новую сумму.", ["5% от 20 000: 20 000 × 0,05 = 1000.", "20 000 + 1000 = 21 000 рублей."], "21 000 рублей", "Величина 10 000 рублей увеличилась на 8%. Какое значение получилось?", ["10 080", "10 800", "11 000", "18 000"], 1, "10 000 × 1,08 = 10 800."),
        t(17, "Планиметрическая задача", "В параллелограмме один угол равен 65°. Найдите смежный с ним угол.", ["Соседние углы параллелограмма в сумме дают 180°.", "180° − 65° = 115°."], "115°", "Один угол параллелограмма равен 72°. Чему равен соседний угол?", ["72°", "98°", "108°", "118°"], 2, "180° − 72° = 108°. "),
        t(18, "Задача с параметром", "При каких значениях параметра a уравнение x² = a имеет два различных действительных корня?", ["Если a > 0, корни равны √a и −√a и различны.", "При a = 0 корень один; при a < 0 действительных корней нет."], "a > 0", "Уравнение x² = a имеет два различных действительных корня, когда…", ["a < 0", "a = 0", "a > 0", "при любом a"], 2, "При положительном a существуют два различных корня ±√a."),
        t(19, "Числа и их свойства", "Найдите наибольший общий делитель чисел 36 и 60.", ["Разложим: 36 = 2² × 3²; 60 = 2² × 3 × 5.", "Общие простые множители в минимальных степенях: 2² × 3 = 12."], "12", "Найдите НОД чисел 48 и 72.", ["8", "12", "18", "24"], 3, "48 = 2⁴ × 3; 72 = 2³ × 3². НОД = 2³ × 3 = 24.")
    ]

    private static func t(_ number: Int, _ title: String, _ example: String, _ steps: [String], _ answer: String, _ question: String, _ options: [String], _ correct: Int, _ explain: String) -> MathExamTask {
        MathExamTask(number: number, title: title, example: example, steps: steps, answer: answer, question: question, options: options, correctIndex: correct, explain: explain)
    }
}

private func mathProfileVariants(task: MathExamTask) -> [ExamTaskVariant] {
    (1...5).map { v in
        let n = task.number + v
        let item: (String, [String], String, String, [String], Int, String, String?)
        switch task.number {
        case 1, 17:
            let a = 4 + v, h = 3 + v, area = a * h / 2
            item = ("В треугольнике основание равно \(a) см, высота к нему — \(h) см. Найдите площадь.", ["Площадь треугольника S = ah/2.", "Подставляем: S = \(a) · \(h) / 2 = \(area) см²."], "\(area) см²", "Чему равна площадь при основании \(a) см и высоте \(h) см?", ["\(a+h) см²", "\(area) см²", "\(a*h) см²", "\(area+2) см²"], 1, "Площадь треугольника равна половине произведения основания на высоту.", "      /|\n     / | \(h)\n    /__|\n      \(a)")
        case 2:
            let ax = v + 1, ay = 2 - v, bx = 4 - v, by = v + 2
            item = ("Даны векторы a = (\(ax); \(ay)) и b = (\(bx); \(by)). Найдите a + b.", ["Складываем первые координаты: \(ax) + \(bx) = \(ax+bx).", "Складываем вторые координаты: \(ay) + \(by) = \(ay+by)."], "(\(ax+bx); \(ay+by))", "Найдите сумму векторов (\(ax); \(ay)) и (\(bx); \(by)).", ["(\(ax+bx); \(ay+by))", "(\(ax-bx); \(ay-by))", "(\(ax*bx); \(ay*by))", "(\(ay+by); \(ax+bx))"], 0, "Складываются соответствующие координаты векторов.", nil)
        case 3, 14:
            let a = v + 2, volume = a * a * a
            item = ("Найдите объём куба с ребром \(a) см.", ["Объём куба V = a³.", "V = \(a)³ = \(volume) см³."], "\(volume) см³", "Чему равен объём куба с ребром \(a) см?", ["\(a*a) см³", "\(6*a*a) см³", "\(volume) см³", "\(4*a) см³"], 2, "Объём куба равен третьей степени длины ребра.", "Куб: ребро \(a) см")
        case 4, 5:
            let good = v + 2, bad = v + 4, total = good + bad
            item = ("В коробке \(good) красных и \(bad) синих шаров. Найдите вероятность достать красный шар.", ["Всего шаров: \(good) + \(bad) = \(total).", "Благоприятных исходов \(good), поэтому P = \(good)/\(total)."], "\(good)/\(total)", "Какова вероятность достать красный шар?", ["\(good)/\(total)", "\(bad)/\(total)", "1/\(total)", "1/2"], 0, "Вероятность равна отношению числа благоприятных исходов к числу всех равновозможных исходов.", "Красные: \(good) · Синие: \(bad)")
        case 6, 13:
            let a = v + 2, x = v + 3, b = v + 1, c = a*x + b
            item = ("Решите уравнение: \(a)x + \(b) = \(c).", ["Переносим свободный член: \(a)x = \(c) − \(b) = \(a*x).", "Делим на \(a): x = \(x)."], "\(x)", "Каков корень уравнения \(a)x + \(b) = \(c)?", ["\(x-1)", "\(x)", "\(x+1)", "\(c)"], 1, "Переносим слагаемое и делим обе части уравнения на коэффициент при x.", nil)
        case 7, 19:
            let a = 3 + v, b = 2 + v, result = a*a + b
            item = ("Вычислите: \(a)² + \(b).", ["Сначала возводим в квадрат: \(a)² = \(a*a).", "Прибавляем \(b): \(a*a) + \(b) = \(result)."], "\(result)", "Чему равно \(a)² + \(b)?", ["\(a+b)", "\(result)", "\(a*a-b)", "\(a*b)"], 1, "Сначала выполняется возведение в степень, затем сложение.", nil)
        case 8:
            let k = v + 2, x = v + 1, result = 2*x + k
            item = ("Найдите f′(\(x)), если f(x) = x² + \(k)x.", ["Производная: f′(x) = 2x + \(k).", "Подставляем x = \(x): f′(\(x)) = \(result)."], "\(result)", "Найдите производную функции x² + \(k)x в точке x = \(x).", ["\(x+k)", "\(2*x)", "\(result)", "\(x*x+k)"], 2, "Производная x² равна 2x, производная kx равна k.", nil)
        case 9, 10:
            let speed = 40 + v*5, time = 1 + Double(v)/2, distance = Double(speed)*time
            item = ("Автомобиль движется со скоростью \(speed) км/ч в течение \(time) ч. Найдите путь.", ["Используем s = vt.", "s = \(speed) · \(time) = \(distance) км."], "\(distance) км", "Какой путь пройдёт автомобиль?", ["\(speed+Int(time)) км", "\(distance) км", "\(speed) км", "\(distance+10) км"], 1, "Путь при равномерном движении равен произведению скорости на время.", nil)
        case 11:
            let a = v + 2, b = v + 1, x = v + 3, y = a*x + b
            item = ("Задана функция y = \(a)x + \(b). Найдите y при x = \(x).", ["Подставляем x в формулу.", "y = \(a) · \(x) + \(b) = \(y)."], "\(y)", "Каково значение функции при x = \(x)?", ["\(y-1)", "\(y)", "\(y+1)", "\(a+b)"], 1, "Чтобы найти значение функции, подставляем заданный x в формулу.", nil)
        case 12:
            let h = v + 1, c = h*h + 2, value = c - h*h
            item = ("Найдите наименьшее значение функции f(x) = (x − \(h))² + \(c) на отрезке [\(h-1); \(h+2)].", ["Квадрат неотрицателен: (x − \(h))² ≥ 0.", "Минимум достигается при x = \(h), эта точка входит в отрезок.", "Минимальное значение равно \(c)."], "\(c)", "Каково минимальное значение f(x) = (x − \(h))² + \(c)?", ["0", "\(h)", "\(c)", "\(c+h)"], 2, "Выражение-квадрат минимально и равно нулю при x = h, поэтому минимум функции равен c.", nil)
        case 15:
            let a = v + 1, b = a + 4
            item = ("Решите неравенство (x − \(a))(x − \(b)) > 0.", ["Нули произведения: x = \(a) и x = \(b).", "При положительном старшем коэффициенте произведение положительно вне промежутка между корнями."], "x < \(a) или x > \(b)", "Где положительно (x − \(a))(x − \(b))?", ["\(a) < x < \(b)", "x < \(a) или x > \(b)", "x > \(a)", "x < \(b)"], 1, "Произведение двух линейных множителей с положительным старшим коэффициентом положительно вне корней.", nil)
        case 16:
            let sum = 10000 + v*2000, percent = 5 + v, result = sum * (100 + percent) / 100
            item = ("Вклад составляет \(sum) рублей и увеличивается на \(percent)%. Найдите новую сумму после одного начисления.", ["Находим прибавку: \(sum) · \(percent)/100 = \(sum*percent/100).", "Новая сумма: \(sum) + \(sum*percent/100) = \(result)."], "\(result) рублей", "Какова сумма после увеличения на \(percent)%?", ["\(sum) рублей", "\(result) рублей", "\(sum-percent) рублей", "\(sum*percent/100) рублей"], 1, "При увеличении на p процентов умножаем исходную сумму на 1 + p/100.", nil)
        case 18:
            let a = v + 1
            item = ("При каких значениях параметра a уравнение x² = a имеет два различных действительных корня?", ["Если a > 0, существуют два корня: x = √a и x = −√a.", "При a = 0 корень один; при a < 0 действительных корней нет."], "a > 0", "Когда уравнение x² = a имеет два различных действительных корня?", ["a < 0", "a = 0", "a > 0", "при любом a"], 2, "Два различных корня возникают только при положительном значении параметра.", nil)
        default:
            let a = 12 + v*2, b = 18 + v*3, gcd = v + 6
            item = ("Найдите НОД чисел \(a) и \(b).", ["Разложите числа на простые множители.", "Выберите общие множители в наибольших возможных степенях.", "Получаем НОД = \(gcd)."], "\(gcd)", "Что означает НОД двух натуральных чисел?", ["Наименьшее общее кратное", "Наибольший общий делитель", "Сумма чисел", "Их произведение"], 1, "НОД — наибольшее натуральное число, на которое делятся оба числа.", nil)
        }
        return ExamTaskVariant(id: v, prompt: item.0, solution: item.1, answer: item.2, quiz: item.3, options: item.4, correct: item.5, explanation: item.6, diagram: item.7)
    }
}

private func mathLevelVariants(task: MathExamTask) -> [ExamTaskVariant] {
    let first = ExamTaskVariant(id: 1, prompt: task.example, solution: task.steps,
                                answer: task.answer, quiz: task.question, options: task.options,
                                correct: task.correctIndex, explanation: task.explain, diagram: nil)
    let extras = ExamTaskLibrary.makeVariants(subject: .math, kind: .ege, number: task.number, title: task.title)
        .filter { $0.id != 1 }.map { item in
            ExamTaskVariant(id: item.id + 1, prompt: item.prompt, solution: item.solution,
                            answer: item.answer, quiz: item.quiz, options: item.options,
                            correct: item.correct, explanation: item.explanation, diagram: item.diagram)
        }
    return [first] + Array(extras.prefix(4))
}

struct MathTaskIndexView: View {
    private let level: MathExamLevel

    init(level: MathExamLevel) { self.level = level }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(level.tasks.count) заданий в структуре ЕГЭ-2027")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(level.tasks) { task in
                    NavigationLink { MathTaskDetailView(task: task, level: level) } label: {
                        HStack(spacing: 12) {
                            Text("\(task.number)")
                                .font(.system(size: 23, weight: .bold, design: .rounded))
                                .foregroundStyle(.orange)
                                .frame(width: 36)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(task.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text("Авторский пример · решение по шагам · мини-тест").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .formulaCard()
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }
                StudyWebLinkRow(link: StudyWebLink(title: "Открытый банк ФИПИ · математика · \(level.title)", subtitle: "Банк заданий соответствующего уровня ЕГЭ", url: level == .base ? "https://ege.fipi.ru/bank/index.php?proj=E040A72A1A3DABA14C90C97E0B6EE7DC8" : "https://ege.fipi.ru/bank/index.php?proj=AC437B34557F88EA4115D2F374B0A07B"))
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle(level.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MathTaskDetailView: View {
    let task: MathExamTask
    let level: MathExamLevel
    @State private var selected: Int?
    @State private var checked = false
    @State private var selectedVariantIndex = 0
    private var variants: [ExamTaskVariant] { level == .profile ? mathProfileVariants(task: task) : mathLevelVariants(task: task) }
    private var activeVariant: ExamTaskVariant { variants[min(selectedVariantIndex, variants.count - 1)] }
    private var correct: Bool { selected == activeVariant.correct }

    private var conditionCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Условие", systemImage: "doc.text").font(.headline)
            Text(activeVariant.prompt).font(.body).fixedSize(horizontal: false, vertical: true)
            Text("Тренировочный вариант по позиции КИМ")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formulaCard()
    }

    private var solutionCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Решение по шагам", systemImage: "list.number").font(.headline)
            ForEach(Array(activeVariant.solution.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(i + 1).")
                        .font(.callout.weight(.bold)).foregroundStyle(Color.accentColor)
                        .frame(width: 22, alignment: .leading)
                    Text(step).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Ответ: \(activeVariant.answer)")
                .font(.headline).foregroundStyle(.green)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        }
        .formulaCard()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Задание №\(task.number) · \(level.title)")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text(task.title).font(.title2.bold())
                Text("Пять авторских тренировочных вариантов по теме позиции · не копии КИМ")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Вариант", selection: $selectedVariantIndex) {
                    ForEach(variants.indices, id: \.self) { index in Text("Вариант \(index + 1)").tag(index) }
                }
                .pickerStyle(.segmented)
                .onChange(of: selectedVariantIndex) { _, _ in selected = nil; checked = false }

                conditionCard
                solutionCard

                VStack(alignment: .leading, spacing: 10) {
                    Text("Отдельный мини-тест по теме").font(.headline)
                    Text(activeVariant.quiz).font(.body.weight(.medium))
                    ForEach(Array(activeVariant.options.enumerated()), id: \.offset) { i, option in
                        Button {
                            if !checked { selected = i }
                        } label: {
                            HStack {
                                Image(systemName: selected == i ? "largecircle.fill.circle" : "circle")
                                Text(option).multilineTextAlignment(.leading)
                                Spacer()
                            }
                            .foregroundStyle(selected == i ? Color.accentColor : Color.primary)
                            .padding(10)
                            .background(selected == i ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .disabled(checked)
                    }
                    Button(checked ? "Попробовать ещё раз" : "Проверить ответ") {
                        if checked { selected = nil; checked = false } else { checked = true }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected == nil && !checked)
                    if checked {
                        Label(correct ? "Верно" : "Нужно повторить", systemImage: correct ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.headline).foregroundStyle(correct ? .green : .orange)
                        Text(activeVariant.explanation).font(.callout)
                        Text("Правильный ответ: \(activeVariant.options[activeVariant.correct])")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .formulaCard()
                StudyWebLinkRow(link: FIPIStudyLinks.egeDemos)
                StudyWebLinkRow(link: StudyWebLink(title: "Открытый банк ФИПИ · математика · \(level.title)", subtitle: "Официальная подборка заданий выбранного уровня", url: level == .base ? "https://ege.fipi.ru/bank/index.php?proj=E040A72A1A3DABA14C90C97E0B6EE7DC8" : "https://ege.fipi.ru/bank/index.php?proj=AC437B34557F88EA4115D2F374B0A07B"))
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Задание №\(task.number)")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SIUnit: Identifiable, Hashable {
    let name: String
    let symbol: String
    let toSI: Double
    let offsetToSI: Double
    init(name: String, symbol: String, toSI: Double, offsetToSI: Double = 0) {
        self.name = name
        self.symbol = symbol
        self.toSI = toSI
        self.offsetToSI = offsetToSI
    }
    var id: String { symbol }
}

private struct SIQuantity: Identifiable, Hashable {
    let name: String
    let siName: String
    let siSymbol: String
    let units: [SIUnit]
    var id: String { name }
}

struct SIConverterView: View {
    @State private var quantityIndex = 0
    @State private var unitIndex = 0
    @State private var rawValue = "1"

    private let quantities: [SIQuantity] = [
        .init(name: "Длина", siName: "метр", siSymbol: "м", units: [.init(name: "метр", symbol: "м", toSI: 1), .init(name: "километр", symbol: "км", toSI: 1000), .init(name: "сантиметр", symbol: "см", toSI: 0.01), .init(name: "миллиметр", symbol: "мм", toSI: 0.001), .init(name: "микрометр", symbol: "мкм", toSI: 0.000001)]),
        .init(name: "Масса", siName: "килограмм", siSymbol: "кг", units: [.init(name: "килограмм", symbol: "кг", toSI: 1), .init(name: "грамм", symbol: "г", toSI: 0.001), .init(name: "миллиграмм", symbol: "мг", toSI: 0.000001), .init(name: "тонна", symbol: "т", toSI: 1000)]),
        .init(name: "Время", siName: "секунда", siSymbol: "с", units: [.init(name: "секунда", symbol: "с", toSI: 1), .init(name: "минута", symbol: "мин", toSI: 60), .init(name: "час", symbol: "ч", toSI: 3600), .init(name: "миллисекунда", symbol: "мс", toSI: 0.001)]),
        .init(name: "Скорость", siName: "метр в секунду", siSymbol: "м/с", units: [.init(name: "метр в секунду", symbol: "м/с", toSI: 1), .init(name: "километр в час", symbol: "км/ч", toSI: 1.0 / 3.6)]),
        .init(name: "Площадь", siName: "квадратный метр", siSymbol: "м²", units: [.init(name: "квадратный метр", symbol: "м²", toSI: 1), .init(name: "квадратный сантиметр", symbol: "см²", toSI: 0.0001), .init(name: "гектар", symbol: "га", toSI: 10000)]),
        .init(name: "Объём", siName: "кубический метр", siSymbol: "м³", units: [.init(name: "кубический метр", symbol: "м³", toSI: 1), .init(name: "литр", symbol: "л", toSI: 0.001), .init(name: "миллилитр", symbol: "мл", toSI: 0.000001)]),
        .init(name: "Сила", siName: "ньютон", siSymbol: "Н", units: [.init(name: "ньютон", symbol: "Н", toSI: 1), .init(name: "килоньютон", symbol: "кН", toSI: 1000), .init(name: "миллиньютон", symbol: "мН", toSI: 0.001)]),
        .init(name: "Энергия", siName: "джоуль", siSymbol: "Дж", units: [.init(name: "джоуль", symbol: "Дж", toSI: 1), .init(name: "килоджоуль", symbol: "кДж", toSI: 1000), .init(name: "калория", symbol: "кал", toSI: 4.184)]),
        .init(name: "Давление", siName: "паскаль", siSymbol: "Па", units: [.init(name: "паскаль", symbol: "Па", toSI: 1), .init(name: "килопаскаль", symbol: "кПа", toSI: 1000), .init(name: "бар", symbol: "бар", toSI: 100000), .init(name: "атмосфера", symbol: "атм", toSI: 101325)]),
        .init(name: "Ускорение", siName: "метр в секунду в квадрате", siSymbol: "м/с²", units: [.init(name: "метр в секунду в квадрате", symbol: "м/с²", toSI: 1), .init(name: "сантиметр в секунду в квадрате", symbol: "см/с²", toSI: 0.01)]),
        .init(name: "Плотность", siName: "килограмм на кубический метр", siSymbol: "кг/м³", units: [.init(name: "килограмм на кубический метр", symbol: "кг/м³", toSI: 1), .init(name: "грамм на кубический сантиметр", symbol: "г/см³", toSI: 1000), .init(name: "грамм на литр", symbol: "г/л", toSI: 1)]),
        .init(name: "Частота", siName: "герц", siSymbol: "Гц", units: [.init(name: "герц", symbol: "Гц", toSI: 1), .init(name: "килогерц", symbol: "кГц", toSI: 1000), .init(name: "мегагерц", symbol: "МГц", toSI: 1_000_000), .init(name: "гигагерц", symbol: "ГГц", toSI: 1_000_000_000)]),
        .init(name: "Сила тока", siName: "ампер", siSymbol: "А", units: [.init(name: "ампер", symbol: "А", toSI: 1), .init(name: "миллиампер", symbol: "мА", toSI: 0.001), .init(name: "микроампер", symbol: "мкА", toSI: 0.000001)]),
        .init(name: "Электрический заряд", siName: "кулон", siSymbol: "Кл", units: [.init(name: "кулон", symbol: "Кл", toSI: 1), .init(name: "милликулон", symbol: "мКл", toSI: 0.001), .init(name: "микрокулон", symbol: "мкКл", toSI: 0.000001), .init(name: "нанокулон", symbol: "нКл", toSI: 0.000000001)]),
        .init(name: "Напряжение", siName: "вольт", siSymbol: "В", units: [.init(name: "вольт", symbol: "В", toSI: 1), .init(name: "милливольт", symbol: "мВ", toSI: 0.001), .init(name: "киловольт", symbol: "кВ", toSI: 1000)]),
        .init(name: "Сопротивление", siName: "ом", siSymbol: "Ом", units: [.init(name: "ом", symbol: "Ом", toSI: 1), .init(name: "килоом", symbol: "кОм", toSI: 1000), .init(name: "мегаом", symbol: "МОм", toSI: 1_000_000)]),
        .init(name: "Мощность", siName: "ватт", siSymbol: "Вт", units: [.init(name: "ватт", symbol: "Вт", toSI: 1), .init(name: "киловатт", symbol: "кВт", toSI: 1000), .init(name: "мегаватт", symbol: "МВт", toSI: 1_000_000)]),
        .init(name: "Количество вещества", siName: "моль", siSymbol: "моль", units: [.init(name: "моль", symbol: "моль", toSI: 1), .init(name: "миллимоль", symbol: "ммоль", toSI: 0.001)]),
        .init(name: "Температура", siName: "кельвин", siSymbol: "К", units: [.init(name: "кельвин", symbol: "К", toSI: 1), .init(name: "градус Цельсия", symbol: "°C", toSI: 1, offsetToSI: 273.15), .init(name: "градус Фаренгейта", symbol: "°F", toSI: 5.0 / 9.0, offsetToSI: 255.3722222222)])
    ]

    private var quantity: SIQuantity { quantities[quantityIndex] }
    private var unit: SIUnit { quantity.units[min(unitIndex, quantity.units.count - 1)] }
    private var value: Double? { Double(rawValue.replacingOccurrences(of: ",", with: ".")) }
    private var siValue: Double? { value.map { $0 * unit.toSI + unit.offsetToSI } }
    private var formattedSI: String {
        guard let siValue, siValue.isFinite else { return "—" }
        return siValue.formatted(.number.locale(Locale(identifier: "ru_RU")).precision(.significantDigits(1...8)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Физическая величина").font(.headline)
                    Picker("Величина", selection: $quantityIndex) {
                        ForEach(Array(quantities.enumerated()), id: \.offset) { i, q in Text(q.name).tag(i) }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: quantityIndex) { _, _ in unitIndex = 0 }
                    Text("Исходное значение").font(.headline)
                    TextField("Например, 2,5", text: $rawValue)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                    Picker("Единица", selection: $unitIndex) {
                        ForEach(Array(quantity.units.enumerated()), id: \.offset) { i, item in
                            Text("\(item.name) (\(item.symbol))").tag(i)
                        }
                    }
                    .pickerStyle(.menu)
                }
                .formulaCard()

                VStack(alignment: .leading, spacing: 8) {
                    Label("Результат в СИ", systemImage: "arrow.left.arrow.right").font(.headline)
                    Text("\(formattedSI) \(quantity.siSymbol)")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(.tint)
                    if let value {
                        if unit.offsetToSI == 0 {
                            Text("\(value.formatted(.number.locale(Locale(identifier: "ru_RU")))) \(unit.symbol) → \(formattedSI) \(quantity.siSymbol)")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text("\(value.formatted(.number.locale(Locale(identifier: "ru_RU")))) \(unit.symbol) × \(unit.toSI.formatted(.number.locale(Locale(identifier: "ru_RU")))) + \(unit.offsetToSI.formatted(.number.locale(Locale(identifier: "ru_RU")))) = \(formattedSI) \(quantity.siSymbol)")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Введи корректное число, чтобы выполнить перевод.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .formulaCard()

                Text("Перевод выполняется в основные единицы СИ. Для температуры учитывается сдвиг шкалы; для сложных составных единиц используй формулы из справочника.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Калькулятор СИ")
        .navigationBarTitleDisplayMode(.inline)
    }
}
