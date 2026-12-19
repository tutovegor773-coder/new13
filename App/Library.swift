import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

private let shortDays = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
private let fullDays = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"]

func clockText(_ minutes: Int) -> String {
    String(format: "%02d:%02d", minutes / 60, minutes % 60)
}

// MARK: - Библиотека расписаний

/// Все загруженные расписания. Ничего не стирается автоматически: каждое можно включить, выключить или удалить.
struct ScheduleLibraryView: View {
    @EnvironmentObject var model: AppModel
    @State private var detail: ScheduleSet?
    @State private var showPast = false
    @State private var confirmAll = false

    private var todayKey: String { DayKey.string(Date()) }

    private var permanents: [ScheduleSet] { Array(model.data.schedules.reversed()) }

    private var daySets: [ScheduleSet] {
        var res: [ScheduleSet] = []
        for (k, arr) in model.data.daySchedules where showPast || k >= todayKey {
            res.append(contentsOf: arr)
        }
        return res.sorted { ($0.date ?? Date.distantPast) < ($1.date ?? Date.distantPast) }
    }

    private var pastCount: Int {
        model.data.daySchedules.filter { $0.key < todayKey }.count
    }

    private func dateText(_ d: Date?) -> String {
        guard let d else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EEEE, d MMMM yyyy"
        return f.string(from: d).capitalizedFirst
    }

    private func permanentSubtitle(_ s: ScheduleSet) -> String {
        let days = Set(s.lessons.map { $0.weekday }).sorted().filter { (1...7).contains($0) }
        let names = days.map { shortDays[$0 - 1] }.joined(separator: ", ")
        return "уроков: \(s.lessons.count)" + (names.isEmpty ? "" : " · " + names)
    }

    private func row(_ s: ScheduleSet, subtitle: String) -> some View {
        HStack(spacing: 10) {
            Button { detail = s } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name.isEmpty ? "Без названия" : s.name).font(.body).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Toggle("", isOn: Binding(get: { s.enabled }, set: { model.setEnabled(s, $0) }))
                .labelsHidden()
        }
        .opacity(s.enabled ? 1 : 0.5)
        .swipeActions {
            Button(role: .destructive) { model.deleteSet(s) } label: { Label("Удалить", systemImage: "trash") }
        }
    }

    var body: some View {
        List {
            Section {
                if permanents.isEmpty { Text("Пока нет").foregroundStyle(.secondary) }
                ForEach(permanents) { s in
                    row(s, subtitle: permanentSubtitle(s))
                }
            } header: { Text("Постоянные (повторяются каждую неделю)") } footer: {
                Text("Для каждого дня недели действует самое новое включённое расписание, где этот день есть. Старые не удаляются: их можно включить обратно или сделать основным.")
            }

            Section {
                if daySets.isEmpty { Text("Пока нет").foregroundStyle(.secondary) }
                ForEach(daySets) { s in
                    row(s, subtitle: dateText(s.date) + " · уроков: \(s.lessons.count)")
                }
                if pastCount > 0 {
                    Toggle("Показать прошедшие дни (\(pastCount))", isOn: $showPast)
                    Button("Удалить прошедшие дни", role: .destructive) { model.deletePastDays() }
                }
            } header: { Text("На отдельные дни") } footer: {
                Text("Расписание на дату полностью заменяет обычный день только в эту дату. Виджет и экран «Сегодня» переключаются на нужный день сами, в полночь.")
            }

            Section {
                Button("Удалить все расписания", role: .destructive) { confirmAll = true }
            }
        }
        .scrollContentBackground(.hidden)
        .background(BackgroundView())
        .navigationTitle("Библиотека")
        .sheet(item: $detail) { ScheduleSetDetail(set: $0) }
        .confirmationDialog("Удалить все загруженные расписания?", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Удалить все", role: .destructive) { model.deleteAllSchedules() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Заметки, замены, настроение и ручные уроки останутся.")
        }
    }
}

struct ScheduleSetDetail: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let set: ScheduleSet

    private var weekdays: [Int] {
        Set(set.lessons.map { $0.weekday }).sorted().filter { (1...7).contains($0) }
    }

    var body: some View {
        NavigationStack {
            List {
                if set.kind == .permanent {
                    ForEach(weekdays, id: \.self) { wd in
                        Section(fullDays[wd - 1]) {
                            ForEach(set.lessons.filter { $0.weekday == wd }.sorted { $0.number < $1.number }) { l in
                                lessonRow(l)
                            }
                        }
                    }
                } else {
                    Section {
                        ForEach(set.lessons.sorted { $0.number < $1.number }) { l in lessonRow(l) }
                    }
                }
                if set.kind == .permanent {
                    Section {
                        Button("Сделать основным") {
                            model.promote(set)
                            dismiss()
                        }
                    } footer: {
                        Text("Основное расписание перекрывает остальные в тех днях, где у него есть уроки.")
                    }
                }
                Section {
                    Button("Удалить это расписание", role: .destructive) {
                        model.deleteSet(set)
                        dismiss()
                    }
                }
            }
            .navigationTitle(set.name.isEmpty ? "Расписание" : set.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
    }

    private func lessonRow(_ l: Lesson) -> some View {
        HStack(spacing: 8) {
            Text("\(l.number).").foregroundStyle(.secondary).frame(width: 26, alignment: .leading)
            Text(titled(l.subject, emoji: model.data.showEmoji)).lineLimit(1)
            Spacer()
            Text(l.room.isEmpty ? l.teacher : "каб. \(l.room)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

// MARK: - Звонки по файлу или фото

struct BellImportButtons: View {
    @EnvironmentObject var model: AppModel
    @State private var showImporter = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        Group {
            Button { showImporter = true } label: {
                Label("Определить звонки по файлу", systemImage: "doc.text.magnifyingglass")
            }
            PhotosPicker(selection: $photo, matching: .images) {
                Label("Определить звонки по фото", systemImage: "camera.viewfinder")
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await model.importBells(from: url) }
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self) { await model.importBellsPhoto(d) }
                photo = nil
            }
        }
    }
}

struct BellImportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let draft: BellDraft

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(draft.bells) { b in
                        HStack {
                            Text("\(b.number) урок")
                            Spacer()
                            Text("\(clockText(b.startMinutes)) – \(clockText(b.endMinutes))")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("Найдено звонков: \(draft.bells.count)") } footer: {
                    Text("Текущее расписание звонков будет заменено. Время можно поправить в Настройки → Звонки.")
                }
            }
            .navigationTitle("Звонки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Применить") {
                        model.applyBells(draft)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Расширенные настройки

struct AdvancedSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var nameDraft = ""
    @State private var confirmMoods = false
    @State private var confirmAll = false

    private func timeBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: minutes.wrappedValue / 60,
                                      minute: minutes.wrappedValue % 60, second: 0, of: Date()) ?? Date()
            },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }
        )
    }

    private var scheduleCount: Int {
        model.data.schedules.count + model.data.daySchedules.values.reduce(0) { $0 + $1.count }
    }

    var body: some View {
        Form {
            Section {
                TextField("Ваше имя", text: $nameDraft)
                Button("Сохранить имя") {
                    let t = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { model.data.userName = t }
                }
                .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || nameDraft.trimmingCharacters(in: .whitespacesAndNewlines) == model.data.userName)
            } header: { Text("Профиль") }

            Section {
                Toggle("Приветствие при входе", isOn: $model.data.showGreeting)
                Toggle("Заставка «Schedule»", isOn: $model.data.showIntro)
                Toggle("Звук заставки", isOn: $model.data.introSound)
                    .disabled(!model.data.showIntro)
                Button("Показать заставку сейчас") { model.introPending = true }
            } header: { Text("Вход в приложение") } footer: {
                Text("Звук играет в обычном режиме. Если на iPhone включён беззвучный режим, заставка пройдёт без звука.")
            }

            Section {
                Toggle("Напоминать об уроке", isOn: $model.data.notificationsEnabled)
                if model.data.notificationsEnabled {
                    Stepper("За \(model.data.notifyMinutes) мин", value: $model.data.notifyMinutes, in: 1...60)
                    Toggle("Только о первом уроке дня", isOn: $model.data.notifyFirstOnly)
                }
            } header: { Text("Уведомления об уроках") }

            Section {
                Toggle("Спрашивать «Как прошел ваш день?»", isOn: $model.data.moodEnabled)
                if model.data.moodEnabled {
                    DatePicker("Время вопроса", selection: timeBinding($model.data.moodMinutes),
                               displayedComponents: .hourAndMinute)
                }
                Toggle("Отчёт в конце месяца", isOn: $model.data.monthlyReportEnabled)
                NavigationLink { MoodView() } label: {
                    Label("История и отчёты", systemImage: "chart.bar")
                }
                Button("Очистить все оценки", role: .destructive) { confirmMoods = true }
            } header: { Text("Настроение") } footer: {
                Text("Вопрос приходит в выбранное время. Оценку (число от 1 до 10) можно написать прямо в уведомлении. В последний день месяца приходит отчёт со средним настроением.")
            }

            Section {
                Toggle("Показывать субботу и воскресенье", isOn: $model.data.showWeekends)
                Toggle("Смайлики у предметов", isOn: $model.data.showEmoji)
            } header: { Text("Расписание") } footer: {
                Text("Если выключено, суббота и воскресенье в «Неделе» показываются только когда там есть уроки.")
            }

            Section {
                NavigationLink { ScheduleLibraryView() } label: {
                    Label("Библиотека расписаний (\(scheduleCount))", systemImage: "tray.full")
                }
                Button("Удалить прошедшие дни", role: .destructive) { model.deletePastDays() }
                Button("Удалить все расписания", role: .destructive) { confirmAll = true }
            } header: { Text("Данные") }
        }
        .scrollContentBackground(.hidden)
        .background(BackgroundView())
        .navigationTitle("Расширенные настройки")
        .onAppear { nameDraft = model.data.userName }
        .confirmationDialog("Очистить все оценки настроения?", isPresented: $confirmMoods, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { model.clearMoods() }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить все загруженные расписания?", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Удалить все", role: .destructive) { model.deleteAllSchedules() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Заметки, замены, настроение и ручные уроки останутся.")
        }
    }
}
