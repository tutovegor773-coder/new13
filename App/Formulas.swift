import SwiftUI

// MARK: - Раздел «Формулы»
// Справочник по физике: категории, поиск, избранное, формула дня, калькулятор («найти любую величину»),
// тренировка (карточки и тест), константы и приставки, личные заметки. Оформление общее с остальным приложением,
// а на экран можно вынести виджет с меняющимися формулами.

// MARK: Общие элементы

private struct FormulaCardSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        return content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isDark ? Color(red: 0.025, green: 0.045, blue: 0.105).opacity(0.84) : Color.white.opacity(0.60))
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(
                        isDark
                            ? LinearGradient(colors: [Color.white.opacity(0.22), Color.blue.opacity(0.22), Color.purple.opacity(0.17)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            : LinearGradient(colors: [Color.white.opacity(0.78), Color.blue.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1
                    )
            }
            .shadow(color: Color.black.opacity(isDark ? 0.18 : 0.06), radius: 12, x: 0, y: 5)
    }
}

extension View {
    func formulaCard() -> some View { modifier(FormulaCardSurface()) }
}

private let superscripts: [Character: Character] = [
    "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "-": "⁻"
]

/// Число в «школьной» записи: 1,5·10⁶, 0,25, 3·10⁻⁸.
func formatNumber(_ x: Double) -> String {
    if x == 0 { return "0" }
    let a = abs(x)
    if a >= 1e6 || a < 1e-3 {
        let e = Int(floor(log10(a)))
        let m = x / pow(10, Double(e))
        var ms = String(format: "%.4g", m).replacingOccurrences(of: ".", with: ",")
        if ms.hasSuffix(",") { ms.removeLast() }
        let es = String(e).map { superscripts[$0] ?? $0 }
        return "\(ms)·10\(String(es))"
    }
    return String(format: "%.6g", x).replacingOccurrences(of: ".", with: ",")
}

private func parseNumber(_ s: String) -> Double? {
    let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
    return t.isEmpty ? nil : Double(t)
}

struct FormulaRow: View {
    @EnvironmentObject var model: AppModel
    let f: Formula

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3).fill(f.cat.color).frame(width: 6)
            VStack(alignment: .leading, spacing: 4) {
                Text(f.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text(f.expr)
                    .font(.system(size: 20, weight: .semibold, design: .serif))
                    .foregroundStyle(.primary)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            Spacer(minLength: 4)
            if model.data.fFav.contains(f.id) {
                Image(systemName: "star.fill").foregroundStyle(.yellow)
            }
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .formulaCard()
    }
}

struct FormulaList: View {
    let formulas: [Formula]
    var body: some View {
        VStack(spacing: 10) {
            ForEach(formulas) { f in
                NavigationLink { FormulaDetailView(f: f) } label: { FormulaRow(f: f) }
                    .buttonStyle(.plain)
            }
        }
    }
}

// MARK: Главный экран раздела

struct FormulasView: View {
    @EnvironmentObject var model: AppModel
    @State private var query = ""
    @State private var showStyle = false
    private let cols = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    private var favorites: [Formula] { model.data.fFav.compactMap { FormulaBook.formula($0) } }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if searching { results } else { home }
                }
                .padding()
            }
            .background(BackgroundView())
            .navigationTitle("Формулы")
            .searchable(text: $query, prompt: "Формула, величина, слово")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showStyle = true } label: { Image(systemName: "paintpalette") }
                }
            }
            .sheet(isPresented: $showStyle) {
                FormulaStyleSheet().presentationDetents([.medium, .large])
            }
        }
    }

    @ViewBuilder private var results: some View {
        let found = FormulaBook.search(query)
        if found.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            FormulaList(formulas: found)
        }
    }

    @ViewBuilder private var home: some View {
        DayFormulaCard()

        HStack(spacing: 12) {
            NavigationLink { TrainerView() } label: {
                toolTile("Тренировка", "Карточки и тест", "brain.head.profile", Color.purple)
            }
            NavigationLink { ConstantsView() } label: {
                toolTile("Константы", "и приставки СИ", "number.square", Color.teal)
            }
        }
        .buttonStyle(.plain)

        NavigationLink { SIConverterView() } label: {
            toolTile("Калькулятор физических величин", "Перевод в основные единицы СИ", "arrow.left.arrow.right", Color.blue)
        }
        .buttonStyle(.plain)

        if !favorites.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("Избранное", systemImage: "star.fill").font(.headline)
                FormulaList(formulas: favorites)
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            Text("Разделы").font(.headline)
            LazyVGrid(columns: cols, spacing: 12) {
                ForEach(FCat.allCases) { c in
                    NavigationLink { CategoryView(cat: c) } label: { categoryTile(c) }
                        .buttonStyle(.plain)
                }
            }
        }
        Text("Всего формул: \(FormulaBook.all.count). Нажмите на формулу, чтобы увидеть пояснения, посчитать и сделать заметку.")
            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }

    private func toolTile(_ title: String, _ sub: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title2).foregroundStyle(color).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(sub).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .formulaCard()
    }

    private func categoryTile(_ c: FCat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: c.icon).font(.title2).foregroundStyle(c.color)
            Text(c.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            Text("\(FormulaBook.list(c).count) формул").font(.caption).foregroundStyle(.secondary)
        }
        .formulaCard()
    }
}

struct CategoryView: View {
    let cat: FCat
    var body: some View {
        ScrollView {
            FormulaList(formulas: FormulaBook.list(cat)).padding()
        }
        .background(BackgroundView())
        .navigationTitle(cat.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Формула дня: меняется каждые сутки.
struct DayFormulaCard: View {
    var body: some View {
        let f = FormulaBook.ofDay()
        NavigationLink { FormulaDetailView(f: f) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Формула дня", systemImage: "sparkles").font(.caption.weight(.semibold))
                    Spacer()
                    Text(f.cat.title).font(.caption)
                }
                Text(f.title).font(.subheadline).lineLimit(2)
                Text(f.expr)
                    .font(.system(size: 30, weight: .semibold, design: .serif))
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text(f.fact).font(.footnote).opacity(0.9).lineLimit(3)
            }
            .foregroundStyle(Color.white)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(colors: [f.cat.color, f.cat.color.mixed(with: .black, 0.55)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: f.cat.color.opacity(0.35), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
    }
}

// MARK: Оформление раздела

struct FormulaStyleSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Тема") {
                    Picker("Тема", selection: $model.data.theme) {
                        ForEach(AppTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    BackgroundPicker()
                } header: { Text("Фон") } footer: {
                    Text("Оформление общее для всего приложения. В виджете формул можно выбрать любое оформление отдельно или «Как в приложении».")
                }
            }
            .navigationTitle("Оформление")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }
}

// MARK: Подробности формулы

struct FormulaDetailView: View {
    @EnvironmentObject var model: AppModel
    let f: Formula
    @State private var note = ""
    @FocusState private var noteFocused: Bool

    private var isFav: Bool { model.data.fFav.contains(f.id) }

    private var shareText: String {
        var t = "\(f.title)\n\(f.expr)\n\nгде:\n"
        for v in f.vars { t += "• \(v.s) — \(v.n), \(v.u)\n" }
        t += "\n\(f.about)"
        return t
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                banner
                varsCard
                VStack(alignment: .leading, spacing: 6) {
                    Label("Простыми словами", systemImage: "text.bubble").font(.headline)
                    Text(f.about)
                }
                .formulaCard()

                VStack(alignment: .leading, spacing: 6) {
                    Label("Интересный факт", systemImage: "lightbulb.fill").font(.headline).foregroundStyle(.yellow)
                    Text(f.fact)
                }
                .formulaCard()

                if !f.solvers.isEmpty {
                    NavigationLink { FormulaCalcView(f: f) } label: {
                        HStack {
                            Image(systemName: "function").font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Посчитать").font(.headline)
                                Text("Найти любую величину по остальным").font(.caption).opacity(0.85)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .foregroundStyle(Color.white)
                        .padding(14)
                        .background(f.cat.color.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Label("Моя заметка", systemImage: "pencil.line").font(.headline)
                    TextField("Например: «вспомнить на контрольной»", text: $note, axis: .vertical)
                        .lineLimit(2...8)
                        .focused($noteFocused)
                }
                .formulaCard()
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(BackgroundView())
        .navigationTitle(f.cat.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: shareText)
                Button {
                    toggleFav()
                } label: {
                    Image(systemName: isFav ? "star.fill" : "star").foregroundStyle(isFav ? Color.yellow : Color.accentColor)
                }
            }
        }
        .onAppear { note = model.data.fNotes[f.id] ?? "" }
        .onChange(of: noteFocused) { _, focused in if !focused { saveNote() } }
        .onDisappear { saveNote() }
    }

    private var banner: some View {
        VStack(spacing: 10) {
            Text(f.title).font(.subheadline).multilineTextAlignment(.center).opacity(0.9)
            Text(f.expr)
                .font(.system(size: 34, weight: .semibold, design: .serif))
                .multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.5)
            ForEach(f.alt, id: \.self) { a in
                Text(a).font(.system(size: 20, weight: .regular, design: .serif)).opacity(0.9)
            }
        }
        .foregroundStyle(Color.white)
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [f.cat.color, f.cat.color.mixed(with: .black, 0.55)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: f.cat.color.opacity(0.35), radius: 14, y: 8)
    }

    private var varsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Что обозначают буквы", systemImage: "character.book.closed").font(.headline)
            ForEach(f.vars) { v in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(v.s)
                        .font(.system(size: 20, weight: .semibold, design: .serif))
                        .frame(width: 52, alignment: .leading)
                    Text(v.n).frame(maxWidth: .infinity, alignment: .leading)
                    Text(v.u).foregroundStyle(.secondary).font(.subheadline)
                }
            }
        }
        .formulaCard()
    }

    private func toggleFav() {
        withAnimation(.smooth) {
            if let i = model.data.fFav.firstIndex(of: f.id) { model.data.fFav.remove(at: i) }
            else { model.data.fFav.append(f.id) }
        }
    }

    private func saveNote() {
        let t = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = model.data.fNotes[f.id] ?? ""
        guard t != old else { return }
        model.data.fNotes[f.id] = t.isEmpty ? nil : t
    }
}

// MARK: Калькулятор

struct FormulaCalcView: View {
    let f: Formula
    @State private var target: String
    @State private var inputs: [String: String]

    init(f: Formula) {
        self.f = f
        _target = State(initialValue: f.solvable.first?.s ?? "")
        var d: [String: String] = [:]
        for (k, v) in f.defaults { d[k] = String(v) }
        _inputs = State(initialValue: d)
    }

    private var result: Double? {
        guard let fn = f.solvers[target] else { return nil }
        var vals: [String: Double] = [:]
        for v in f.vars where v.s != target {
            guard let x = parseNumber(inputs[v.s] ?? "") else { return nil }
            vals[v.s] = x
        }
        guard let r = fn(V(d: vals)), r.isFinite else { return nil }
        return r
    }

    private var targetVar: FVar? { f.vars.first { $0.s == target } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 4) {
                    Text(f.expr).font(.system(size: 28, weight: .semibold, design: .serif))
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text(f.title).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .formulaCard()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Найти").font(.headline)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(f.solvable) { v in
                                Button { target = v.s } label: {
                                    Text("\(v.s) — \(v.n)")
                                        .font(.subheadline)
                                        .padding(.horizontal, 12).padding(.vertical, 8)
                                        .background(target == v.s ? f.cat.color : Color.primary.opacity(0.1), in: Capsule())
                                        .foregroundStyle(target == v.s ? Color.white : Color.primary)
                                }
                            }
                        }
                    }
                }

                VStack(spacing: 10) {
                    ForEach(f.vars.filter { $0.s != target }) { v in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(v.s).font(.system(size: 18, weight: .semibold, design: .serif))
                                Text(v.n).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            TextField("0", text: Binding(
                                get: { inputs[v.s] ?? "" },
                                set: { inputs[v.s] = $0 }))
                                .keyboardType(.numbersAndPunctuation)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 120)
                                .textFieldStyle(.roundedBorder)
                            Text(v.u).font(.caption).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                        }
                    }
                }
                .formulaCard()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Результат").font(.caption).foregroundStyle(.secondary)
                    if let r = result, let v = targetVar {
                        Text("\(v.s) = \(formatNumber(r)) \(v.u)")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .minimumScaleFactor(0.5).lineLimit(2)
                            .textSelection(.enabled)
                    } else {
                        Text("Введите остальные значения (в единицах СИ)")
                            .foregroundStyle(.secondary)
                    }
                }
                .formulaCard()

                Text("Углы вводите в градусах. Для степеней можно писать 1.5e-3 (переключите клавиатуру на буквы). Подставляйте значения в единицах СИ: метры, килограммы, секунды.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(BackgroundView())
        .navigationTitle("Калькулятор")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Тренировка

struct TrainerView: View {
    @EnvironmentObject var model: AppModel
    @State private var scope = "all"

    private var pool: [Formula] {
        switch scope {
        case "all": return FormulaBook.all
        case "fav": return model.data.fFav.compactMap { FormulaBook.formula($0) }
        default: return FCat(rawValue: scope).map { FormulaBook.list($0) } ?? FormulaBook.all
        }
    }

    var body: some View {
        let p = pool
        let known = p.filter { model.data.fKnown.contains($0.id) }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Что учим").font(.headline)
                    Picker("Что учим", selection: $scope) {
                        Text("Все формулы").tag("all")
                        Text("Избранное").tag("fav")
                        ForEach(FCat.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu)
                    ProgressView(value: Double(known), total: Double(max(1, p.count)))
                    Text("Выучено \(known) из \(p.count)").font(.footnote).foregroundStyle(.secondary)
                }
                .formulaCard()

                if p.isEmpty {
                    Text("В этом наборе пока пусто. Добавьте формулы в избранное звёздочкой.")
                        .foregroundStyle(.secondary).formulaCard()
                } else {
                    NavigationLink { FlashcardsView(pool: p) } label: {
                        modeTile("Карточки", "Вспомните формулу, потом переверните карточку", "rectangle.stack.fill", .purple)
                    }
                    NavigationLink { QuizView(pool: p) } label: {
                        modeTile("Тест на 10 вопросов", "Рекорд: \(model.data.fBest) из 10", "checkmark.seal.fill", .green)
                    }
                    Button(role: .destructive) {
                        let ids = Set(p.map { $0.id })
                        model.data.fKnown.removeAll { ids.contains($0) }
                    } label: {
                        Label("Сбросить прогресс этого набора", systemImage: "arrow.counterclockwise")
                    }
                    .font(.footnote)
                }
            }
            .buttonStyle(.plain)
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Тренировка")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func modeTile(_ title: String, _ sub: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title).foregroundStyle(color).frame(width: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(sub).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .formulaCard()
    }
}

struct FlashcardsView: View {
    @EnvironmentObject var model: AppModel
    let pool: [Formula]
    @State private var queue: [String] = []
    @State private var total = 0
    @State private var flipped = false
    @State private var started = false

    private var current: Formula? { queue.first.flatMap { FormulaBook.formula($0) } }

    var body: some View {
        VStack(spacing: 16) {
            if let f = current {
                ProgressView(value: Double(total - queue.count), total: Double(max(1, total)))
                Text("Осталось карточек: \(queue.count)").font(.footnote).foregroundStyle(.secondary)
                ZStack {
                    face(front: true, f)
                        .opacity(flipped ? 0 : 1)
                    face(front: false, f)
                        .opacity(flipped ? 1 : 0)
                        .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                }
                .rotation3DEffect(.degrees(flipped ? 180 : 0), axis: (x: 0, y: 1, z: 0))
                .animation(.spring(response: 0.5, dampingFraction: 0.8), value: flipped)
                .onTapGesture { flipped.toggle() }

                if flipped {
                    HStack(spacing: 12) {
                        Button { answer(known: false) } label: {
                            Label("Не помню", systemImage: "arrow.uturn.right").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered).tint(.orange)
                        Button { answer(known: true) } label: {
                            Label("Знаю", systemImage: "checkmark").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).tint(.green)
                    }
                    .controlSize(.large)
                } else {
                    Text("Коснитесь карточки, чтобы увидеть ответ").font(.footnote).foregroundStyle(.secondary)
                }
            } else if started {
                ContentUnavailableView("Все карточки пройдены", systemImage: "party.popper",
                                       description: Text("Выучено \(pool.filter { model.data.fKnown.contains($0.id) }.count) из \(pool.count)."))
                Button("Начать заново") {
                    let ids = Set(pool.map { $0.id })
                    model.data.fKnown.removeAll { ids.contains($0) }
                    start()
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .background(BackgroundView())
        .navigationTitle("Карточки")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if !started { start() } }
    }

    private func face(front: Bool, _ f: Formula) -> some View {
        VStack(spacing: 12) {
            Text(f.cat.title).font(.caption.weight(.semibold)).foregroundStyle(f.cat.color)
            if front {
                Spacer()
                Text(f.title).font(.title2.bold()).multilineTextAlignment(.center)
                Text("Запишите формулу").font(.footnote).foregroundStyle(.secondary)
                Spacer()
            } else {
                Text(f.expr)
                    .font(.system(size: 30, weight: .semibold, design: .serif))
                    .lineLimit(2).minimumScaleFactor(0.5).multilineTextAlignment(.center)
                ForEach(f.vars) { v in
                    HStack {
                        Text(v.s).font(.system(size: 16, weight: .semibold, design: .serif)).frame(width: 46, alignment: .leading)
                        Text(v.n).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 360, maxHeight: 420)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(f.cat.color.opacity(0.5), lineWidth: 2))
    }

    private func start() {
        let fresh = pool.filter { !model.data.fKnown.contains($0.id) }
        queue = fresh.shuffled().map { $0.id }
        total = queue.count
        flipped = false
        started = true
    }

    private func answer(known: Bool) {
        guard let id = queue.first else { return }
        flipped = false
        withAnimation(.smooth) {
            queue.removeFirst()
            if known {
                if !model.data.fKnown.contains(id) { model.data.fKnown.append(id) }
            } else {
                queue.append(id)
                total = max(total, queue.count)
            }
        }
    }
}

struct QuizQuestion {
    let text: String
    let options: [String]
    let correct: Int
    let explain: String
}

struct QuizView: View {
    @EnvironmentObject var model: AppModel
    let pool: [Formula]
    @State private var questions: [QuizQuestion] = []
    @State private var index = 0
    @State private var picked: Int?
    @State private var score = 0
    @State private var finished = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if finished {
                    resultView
                } else if index < questions.count {
                    let q = questions[index]
                    ProgressView(value: Double(index), total: Double(questions.count))
                    Text("Вопрос \(index + 1) из \(questions.count)").font(.footnote).foregroundStyle(.secondary)
                    Text(q.text).font(.title3.bold())
                    ForEach(q.options.indices, id: \.self) { i in
                        Button { choose(i, q) } label: {
                            Text(q.options[i])
                                .font(.system(size: 18, weight: .medium, design: .serif))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(optionColor(i, q), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                        .disabled(picked != nil)
                    }
                    if picked != nil {
                        Text(q.explain).font(.footnote).foregroundStyle(.secondary)
                        Button(index + 1 < questions.count ? "Дальше" : "Результат") { next() }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Тест")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if questions.isEmpty { questions = Self.build(from: pool) } }
    }

    private var resultView: some View {
        VStack(spacing: 14) {
            Image(systemName: score >= 8 ? "trophy.fill" : "flag.checkered").font(.system(size: 54)).foregroundStyle(.yellow)
            Text("\(score) из \(questions.count)").font(.system(size: 44, weight: .bold, design: .rounded))
            Text(score >= 8 ? "Отлично!" : (score >= 5 ? "Неплохо, можно лучше" : "Повторите карточки и попробуйте ещё"))
                .foregroundStyle(.secondary)
            Text("Рекорд: \(model.data.fBest) из 10").font(.footnote).foregroundStyle(.secondary)
            Button("Ещё раз") {
                questions = Self.build(from: pool)
                index = 0; score = 0; picked = nil; finished = false
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
    }

    private func optionColor(_ i: Int, _ q: QuizQuestion) -> Color {
        guard let p = picked else { return Color.primary.opacity(0.08) }
        if i == q.correct { return Color.green.opacity(0.35) }
        if i == p { return Color.red.opacity(0.35) }
        return Color.primary.opacity(0.05)
    }

    private func choose(_ i: Int, _ q: QuizQuestion) {
        guard picked == nil else { return }
        picked = i
        if i == q.correct { score += 1 }
    }

    private func next() {
        if index + 1 < questions.count {
            index += 1
            picked = nil
        } else {
            finished = true
            if score > model.data.fBest { model.data.fBest = score }
        }
    }

    /// 10 вопросов двух видов: «какая формула?» и «что обозначает буква?».
    static func build(from pool: [Formula]) -> [QuizQuestion] {
        let all = FormulaBook.all
        var out: [QuizQuestion] = []
        for f in pool.shuffled().prefix(10) {
            if Bool.random() || f.vars.isEmpty {
                var opts = [f.expr]
                for o in all.shuffled() where o.expr != f.expr && !opts.contains(o.expr) {
                    opts.append(o.expr)
                    if opts.count == 4 { break }
                }
                opts.shuffle()
                out.append(QuizQuestion(text: "Какая формула описывает: «\(f.title)»?", options: opts,
                                        correct: opts.firstIndex(of: f.expr) ?? 0,
                                        explain: "\(f.title): \(f.expr)"))
            } else {
                let v = f.vars.randomElement()!
                var opts = [v.n]
                for o in all.shuffled() {
                    for w in o.vars.shuffled() where w.n != v.n && !opts.contains(w.n) {
                        opts.append(w.n)
                        break
                    }
                    if opts.count == 4 { break }
                }
                opts.shuffle()
                out.append(QuizQuestion(text: "Что обозначает «\(v.s)» в формуле\n\(f.expr)?", options: opts,
                                        correct: opts.firstIndex(of: v.n) ?? 0,
                                        explain: "\(v.s) — \(v.n), единица: \(v.u)."))
            }
        }
        return out
    }
}

// MARK: Константы и приставки

struct ConstantsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Физические постоянные").font(.headline)
                VStack(spacing: 0) {
                    ForEach(Array(PhysConstants.all.enumerated()), id: \.offset) { i, c in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(c.symbol)
                                .font(.system(size: 18, weight: .semibold, design: .serif))
                                .frame(width: 56, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).font(.subheadline)
                                Text("\(c.value) \(c.unit)").font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 8)
                        if i < PhysConstants.all.count - 1 { Divider() }
                    }
                }
                .formulaCard()

                Text("Приставки СИ").font(.headline).padding(.top, 6)
                VStack(spacing: 0) {
                    ForEach(Array(PhysConstants.prefixes.enumerated()), id: \.offset) { i, p in
                        HStack {
                            Text(p.name).frame(width: 90, alignment: .leading)
                            Text(p.sym).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                            Spacer()
                            Text(p.factor).font(.system(size: 17, weight: .medium, design: .serif))
                        }
                        .padding(.vertical, 8)
                        if i < PhysConstants.prefixes.count - 1 { Divider() }
                    }
                }
                .formulaCard()
            }
            .padding()
        }
        .background(BackgroundView())
        .navigationTitle("Константы")
        .navigationBarTitleDisplayMode(.inline)
    }
}
