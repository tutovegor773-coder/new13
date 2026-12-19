import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers

// MARK: - Вспомогательное

struct PreviewItem: Identifiable {
    let id = UUID()
    let url: URL
}

extension ScheduleEngine {
    /// Ближайший день, когда есть урок по предмету (сегодняшний, если он ещё не закончился).
    func nextDate(ofSubject subject: String, from ref: Date = Date()) -> Date? {
        let start = cal.startOfDay(for: ref)
        let key = subject.lowercased()
        for i in 0..<42 {
            guard let d = cal.date(byAdding: .day, value: i, to: start) else { continue }
            if lessons(on: d).contains(where: { $0.subject.lowercased() == key && $0.end > ref }) { return d }
        }
        return nil
    }
}

/// Просмотр фото и файлов (PDF, документы и т. д.) средствами системы.
struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

// MARK: - Вложения

struct AttachmentThumb: View {
    let attachment: NoteAttachment
    var size: CGFloat = 68
    @State private var image: UIImage?

    var body: some View {
        Group {
            if attachment.isImage {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.gray.opacity(0.2)
                }
            } else {
                VStack(spacing: 3) {
                    Image(systemName: "doc.fill").font(.title3)
                    Text(attachment.title)
                        .font(.system(size: 9))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .padding(4)
            }
        }
        .frame(width: size, height: size)
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: attachment.id) {
            guard attachment.isImage else { return }
            let url = Store.attachmentURL(attachment)
            let thumb = await Task.detached { () -> UIImage? in
                UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 200, height: 200))
            }.value
            image = thumb
        }
    }
}

struct AttachmentStrip: View {
    let attachments: [NoteAttachment]
    var onPreview: (URL) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { a in
                    AttachmentThumb(attachment: a)
                        .onTapGesture { onPreview(Store.attachmentURL(a)) }
                }
            }
        }
    }
}

// MARK: - Вкладка «Заметки»

struct NotesView: View {
    @EnvironmentObject var model: AppModel
    @State private var filter = 0          // 0 — актуальные, 1 — выполненные, 2 — все
    @State private var editing: Note?
    @State private var preview: PreviewItem?

    private var shown: [Note] {
        model.data.notes.filter { n in
            switch filter {
            case 0: return !n.done
            case 1: return n.done
            default: return true
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Показать", selection: $filter) {
                        Text("Актуальные").tag(0)
                        Text("Готово").tag(1)
                        Text("Все").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(Color.clear)

                if shown.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "note.text").font(.system(size: 44)).foregroundStyle(.secondary)
                        Text(filter == 1 ? "Выполненных заметок пока нет" : "Заметок пока нет")
                            .font(.headline)
                        Text("Нажмите «+», чтобы записать домашнее задание или напоминание. К заметке можно прикрепить фото и файлы.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                ForEach(shown) { n in
                    NoteCard(note: n, onOpen: { editing = n }, onPreview: { preview = PreviewItem(url: $0) })
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .swipeActions {
                            Button(role: .destructive) { model.deleteNote(n) } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(BackgroundView())
            .navigationTitle("Заметки")
            .safeAreaInset(edge: .bottom) {
                Button { editing = Note() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 64, height: 64)
                        .background(Circle().fill(Lavender.deep))
                        .shadow(color: Color.black.opacity(0.25), radius: 8, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Новая заметка")
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
                .padding(.bottom, 8)
            }
            .sheet(item: $editing) { NoteEditor(note: $0) }
            .sheet(item: $preview) { QuickLookView(url: $0.url).ignoresSafeArea() }
        }
    }
}

struct NoteCard: View {
    @EnvironmentObject var model: AppModel
    let note: Note
    var onOpen: () -> Void
    var onPreview: (URL) -> Void

    private var dateText: String? {
        guard let d = note.date else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM, EE"
        return f.string(from: d)
    }

    private var overdue: Bool {
        guard let d = note.date, !note.done else { return false }
        return d < Calendar.current.startOfDay(for: Date())
    }

    private func chip(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    withAnimation { model.toggleDone(note) }
                } label: {
                    Image(systemName: note.done ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(note.done ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if !note.subject.isEmpty {
                            chip(titled(note.subject, emoji: model.data.showEmoji), Palette.color(for: note.subject))
                        }
                        if let t = dateText {
                            chip(t, overdue ? Color.red : Color.blue)
                        }
                    }
                    Text(note.title.isEmpty ? "Без названия" : note.title)
                        .font(.headline)
                        .strikethrough(note.done)
                    if !note.text.isEmpty {
                        Text(note.text).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                    }
                }
                Spacer(minLength: 0)
            }
            if !note.attachments.isEmpty {
                AttachmentStrip(attachments: note.attachments, onPreview: onPreview)
            }
        }
        .glassCard()
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
        .opacity(note.done ? 0.65 : 1)
    }
}

// MARK: - Редактор заметки

struct NoteEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var note: Note
    @State private var hasDate: Bool
    @State private var added: [NoteAttachment] = []      // добавлены в этом окне (при отмене удаляются)
    @State private var removed: [NoteAttachment] = []    // удалены в этом окне (файлы стираются при сохранении)
    @State private var photos: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var preview: PreviewItem?

    init(note: Note) {
        _note = State(initialValue: note)
        _hasDate = State(initialValue: note.date != nil)
    }

    private var exists: Bool { model.data.notes.contains { $0.id == note.id } }

    private var subjectOptions: [String] {
        var list = model.subjects
        if !note.subject.isEmpty && !list.contains(note.subject) { list.append(note.subject) }
        return list
    }

    private var dateBinding: Binding<Date> {
        Binding(get: { note.date ?? Date() }, set: { note.date = $0 })
    }

    private var isEmpty: Bool {
        note.title.trimmingCharacters(in: .whitespaces).isEmpty
            && note.text.trimmingCharacters(in: .whitespaces).isEmpty
            && note.attachments.isEmpty
    }

    private func addFiles(_ urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let d = try? Data(contentsOf: url) else { continue }
            let ext = url.pathExtension.lowercased()
            let isImg = ["jpg", "jpeg", "png", "heic", "gif", "webp"].contains(ext)
            if let a = Store.addAttachment(data: d, title: url.lastPathComponent, isImage: isImg) {
                note.attachments.append(a)
                added.append(a)
            }
        }
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard let d = try? await item.loadTransferable(type: Data.self) else { continue }
            let jpeg = UIImage(data: d)?.jpegData(compressionQuality: 0.85) ?? d
            let title = "Фото \(note.attachments.count + 1).jpg"
            if let a = Store.addAttachment(data: jpeg, title: title, isImage: true) {
                note.attachments.append(a)
                added.append(a)
            }
        }
        photos = []
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Заголовок", text: $note.title)
                    TextField("Текст заметки", text: $note.text, axis: .vertical)
                        .lineLimit(3...10)
                }

                Section {
                    Picker("Предмет", selection: $note.subject) {
                        Text("Без предмета").tag("")
                        ForEach(subjectOptions, id: \.self) { s in
                            Text(titled(s, emoji: model.data.showEmoji)).tag(s)
                        }
                    }
                    Toggle("К дате", isOn: $hasDate)
                    if hasDate {
                        DatePicker("Дата", selection: dateBinding, displayedComponents: .date)
                        if !note.subject.isEmpty {
                            Button("К следующему уроку предмета") {
                                if let d = model.engine.nextDate(ofSubject: note.subject) { note.date = d }
                            }
                        }
                    }
                } header: { Text("К чему относится") } footer: {
                    Text(note.subject.isEmpty
                         ? "Если указать предмет или дату, заметка появится на вкладке «Сегодня» в нужный день."
                         : "Заметка появится на вкладке «Сегодня» в дни, когда есть этот предмет.")
                }

                Section {
                    ForEach(note.attachments) { a in
                        HStack(spacing: 12) {
                            AttachmentThumb(attachment: a, size: 44)
                            Text(a.title).lineLimit(1)
                            Spacer()
                            Button {
                                preview = PreviewItem(url: Store.attachmentURL(a))
                            } label: { Image(systemName: "eye") }
                            .buttonStyle(.borderless)
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets {
                            let a = note.attachments[i]
                            if added.contains(where: { $0.id == a.id }) {
                                Store.removeAttachment(a)
                                added.removeAll { $0.id == a.id }
                            } else {
                                removed.append(a)
                            }
                        }
                        note.attachments.remove(atOffsets: offsets)
                    }
                    PhotosPicker(selection: $photos, maxSelectionCount: 10, matching: .images) {
                        Label("Прикрепить фото", systemImage: "photo.on.rectangle")
                    }
                    Button { showFiles = true } label: {
                        Label("Прикрепить файл", systemImage: "paperclip")
                    }
                } header: { Text("Вложения") } footer: {
                    Text("Фото и файлы хранятся только на устройстве. Нажмите на значок глаза, чтобы открыть вложение.")
                }

                if exists {
                    Section {
                        Toggle("Выполнено", isOn: $note.done)
                        Button("Удалить заметку", role: .destructive) {
                            model.deleteNote(note)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(exists ? "Заметка" : "Новая заметка")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: hasDate) { _, on in
                note.date = on ? (note.date ?? Calendar.current.startOfDay(for: Date())) : nil
            }
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                Task { await addPhotos(items) }
            }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { addFiles(urls) }
            }
            .sheet(item: $preview) { QuickLookView(url: $0.url).ignoresSafeArea() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") {
                        for a in added { Store.removeAttachment(a) }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        for a in removed { Store.removeAttachment(a) }
                        model.saveNote(note)
                        dismiss()
                    }
                    .disabled(isEmpty)
                }
            }
        }
    }
}

// MARK: - Заметки на вкладке «Сегодня»

struct TodayNotesCard: View {
    @EnvironmentObject var model: AppModel
    let notes: [Note]
    @State private var editing: Note?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Заметки на сегодня", systemImage: "note.text").font(.headline)
            ForEach(notes) { n in
                HStack(spacing: 10) {
                    Button {
                        withAnimation { model.toggleDone(n) }
                    } label: {
                        Image(systemName: "circle").font(.title3).foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(n.title.isEmpty ? (n.text.isEmpty ? "Без названия" : n.text) : n.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        if !n.subject.isEmpty {
                            Text(titled(n.subject, emoji: model.data.showEmoji))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if !n.attachments.isEmpty {
                        Image(systemName: "paperclip").foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { editing = n }
            }
        }
        .glassCard()
        .sheet(item: $editing) { NoteEditor(note: $0) }
    }
}
