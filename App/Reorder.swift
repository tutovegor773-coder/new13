import SwiftUI
import UIKit

// MARK: - Перестановка уроков удержанием пальца (вкладка «Сегодня»)
//
// Как это работает:
// • Удерживаете урок ~1 с — карточка «поднимается» (лёгкая вибрация), дальше тащите вверх или вниз.
// • Остальные карточки плавно расступаются, освобождая место.
// • Урок занимает «место» того, на чьё место его поставили: меняются порядковый номер
//   и время (берётся закреплённое время звонка этого номера).
// • У края экрана список сам прокручивается.
// • Порядок запоминается для конкретного дня (ScheduleEngine.applyManualOrder), его видят
//   «Неделя», уведомления и виджет. Кнопка «Вернуть исходный порядок» сбрасывает перестановку.

/// Высоты карточек: нужны, чтобы считать положение каждой карточки вручную и двигать их плавно.
private struct LessonHeightKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Находит UIScrollView, внутри которого лежит список (нужен для автопрокрутки у края экрана).
private struct ScrollViewFinder: UIViewRepresentable {
    let onFound: (UIScrollView) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            var current: UIView? = uiView.superview
            while let c = current {
                if let sv = c as? UIScrollView {
                    onFound(sv)
                    return
                }
                current = c.superview
            }
        }
    }
}

/// Удержание + перетаскивание на UIKit: срабатывает на любом уроке, после удержания забирает палец у прокрутки.
private struct HoldAndDrag: UIViewRepresentable {
    static let holdDuration: TimeInterval = 1.0

    let onBegan: () -> Void
    let onMoved: (CGFloat, CGFloat) -> Void
    let onEnded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let g = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handle(_:)))
        g.minimumPressDuration = Self.holdDuration
        g.allowableMovement = 12
        v.addGestureRecognizer(g)
        context.coordinator.parent = self
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject {
        var parent: HoldAndDrag?
        private var startY: CGFloat = 0

        @objc func handle(_ g: UILongPressGestureRecognizer) {
            guard let parent else { return }
            let y = g.location(in: nil).y
            switch g.state {
            case .began:
                startY = y
                parent.onBegan()
                parent.onMoved(0, y)
            case .changed:
                parent.onMoved(y - startY, y)
            case .ended, .cancelled, .failed:
                parent.onEnded()
            default:
                break
            }
        }
    }
}

// MARK: - Контроллер перетаскивания

final class ReorderController: NSObject, ObservableObject {
    static let spacing: CGFloat = 14
    static let fallbackHeight: CGFloat = 72

    /// Текущий порядок (исходные номера уроков).
    @Published var order: [Int] = []
    @Published var heights: [Int: CGFloat] = [:]
    @Published var draggingID: Int?
    /// Смещение пальца от начала перетаскивания.
    @Published var dragY: CGFloat = 0
    /// На сколько список прокрутился за время перетаскивания.
    @Published var scrollDelta: CGFloat = 0

    weak var scrollView: UIScrollView?

    private var startY: CGFloat = 0
    private var startOffset: CGFloat = 0
    private var fingerY: CGFloat?
    private var link: CADisplayLink?
    private let selection = UISelectionFeedbackGenerator()
    private let impact = UIImpactFeedbackGenerator(style: .medium)

    func height(_ id: Int) -> CGFloat { heights[id] ?? Self.fallbackHeight }

    /// Верхняя граница каждой карточки в «ячейках» списка.
    func slotY(_ ids: [Int]) -> [Int: CGFloat] {
        var y: CGFloat = 0
        var res: [Int: CGFloat] = [:]
        for id in ids {
            res[id] = y
            y += height(id) + Self.spacing
        }
        return res
    }

    func totalHeight(_ ids: [Int]) -> CGFloat {
        guard !ids.isEmpty else { return 0 }
        return ids.reduce(CGFloat(0)) { $0 + height($1) + Self.spacing } - Self.spacing
    }

    func yPosition(of id: Int, slots: [Int: CGFloat]) -> CGFloat {
        if id == draggingID { return startY + dragY + scrollDelta }
        return slots[id] ?? 0
    }

    // MARK: Жест

    func begin(_ id: Int) {
        guard draggingID == nil, order.contains(id) else { return }
        startY = slotY(order)[id] ?? 0
        startOffset = scrollView?.contentOffset.y ?? 0
        dragY = 0
        scrollDelta = 0
        fingerY = nil
        draggingID = id
        impact.impactOccurred()
        selection.prepare()
        startAutoScroll()
    }

    func drag(translation: CGFloat, fingerY: CGFloat) {
        guard draggingID != nil else { return }
        dragY = translation
        self.fingerY = fingerY
        reorderIfNeeded()
    }

    /// Завершает перетаскивание и возвращает итоговый порядок (nil — если ничего не тащили).
    @discardableResult
    func end() -> [Int]? {
        guard draggingID != nil else { return nil }
        stopAutoScroll()
        let final = order
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            draggingID = nil
            dragY = 0
            scrollDelta = 0
        }
        return final
    }

    /// Меняет карточки местами, когда край перетаскиваемой доходит до середины соседней.
    private func reorderIfNeeded() {
        guard let id = draggingID else { return }
        var steps = 0
        while steps < order.count {
            steps += 1
            guard let idx = order.firstIndex(of: id) else { return }
            let top = startY + dragY + scrollDelta
            let bottom = top + height(id)
            let slots = slotY(order)
            if idx + 1 < order.count {
                let n = order[idx + 1]
                let center = (slots[n] ?? 0) + height(n) / 2
                if bottom > center {
                    order.swapAt(idx, idx + 1)
                    selection.selectionChanged()
                    continue
                }
            }
            if idx > 0 {
                let p = order[idx - 1]
                let center = (slots[p] ?? 0) + height(p) / 2
                if top < center {
                    order.swapAt(idx, idx - 1)
                    selection.selectionChanged()
                    continue
                }
            }
            break
        }
    }

    // MARK: Автопрокрутка у края экрана

    private func startAutoScroll() {
        guard scrollView != nil, link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stopAutoScroll() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard draggingID != nil, let f = fingerY, let sv = scrollView else { return }
        let frame = sv.convert(sv.bounds, to: nil)
        let inset = sv.adjustedContentInset
        let top = frame.minY + inset.top
        let bottom = frame.maxY - inset.bottom
        let zone: CGFloat = 90
        var v: CGFloat = 0
        if f < top + zone {
            v = -min(1, (top + zone - f) / zone)
        } else if f > bottom - zone {
            v = min(1, (f - (bottom - zone)) / zone)
        }
        guard v != 0 else { return }
        let dt = CGFloat(l.targetTimestamp - l.timestamp)
        let minY = -inset.top
        let maxY = max(minY, sv.contentSize.height - sv.bounds.height + inset.bottom)
        let y = min(max(sv.contentOffset.y + v * 750 * dt, minY), maxY)
        guard abs(y - sv.contentOffset.y) > 0.01 else { return }
        sv.contentOffset = CGPoint(x: sv.contentOffset.x, y: y)
        scrollDelta = y - startOffset
        reorderIfNeeded()
    }

    deinit { link?.invalidate() }
}

// MARK: - Список уроков с перестановкой

struct ReorderableLessons: View {
    @EnvironmentObject var model: AppModel
    let lessons: [ResolvedLesson]
    let date: Date
    let now: Date
    @Binding var isReordering: Bool

    @StateObject private var ctl = ReorderController()

    private var ids: [Int] { lessons.map { $0.origNumber } }

    /// Порядок для показа: пока данные не обновились — берём порядок из расписания.
    private var shownOrder: [Int] {
        let base = ids
        if ctl.order.count == base.count, Set(ctl.order) == Set(base) { return ctl.order }
        return base
    }

    /// Урок + номер и время того «места», на котором он сейчас стоит.
    private func displayLesson(_ id: Int, order: [Int]) -> ResolvedLesson? {
        guard let k = order.firstIndex(of: id), k < lessons.count,
              var l = lessons.first(where: { $0.origNumber == id }) else { return nil }
        l.number = lessons[k].number
        l.start = lessons[k].start
        l.end = lessons[k].end
        return l
    }

    private var hasManualOrder: Bool { model.data.dayOrders[DayKey.string(date)] != nil }

    var body: some View {
        let order = shownOrder
        let slots = ctl.slotY(order)
        let ready = order.allSatisfy { ctl.heights[$0] != nil }
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                ForEach(order, id: \.self) { id in
                    if let l = displayLesson(id, order: order) {
                        card(l, id: id, y: ctl.yPosition(of: id, slots: slots))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: ctl.totalHeight(order), alignment: .topLeading)
            .opacity(ready ? 1 : 0)
            .background(ScrollViewFinder { sv in
                if ctl.scrollView !== sv { ctl.scrollView = sv }
            })
            .onPreferenceChange(LessonHeightKey.self) { h in
                if ctl.heights != h { ctl.heights = h }
            }

            if hasManualOrder && ctl.draggingID == nil {
                Button {
                    withAnimation(.smooth) { model.resetLessonOrder(for: date) }
                } label: {
                    Label("Вернуть исходный порядок", systemImage: "arrow.uturn.backward")
                        .font(.footnote.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .onAppear { ctl.order = ids }
        .onDisappear { finish() }
        .onChange(of: ids) { _, new in
            if ctl.draggingID == nil { ctl.order = new }
        }
        .onChange(of: ctl.draggingID) { _, new in
            isReordering = (new != nil)
        }
    }

    private func card(_ l: ResolvedLesson, id: Int, y: CGFloat) -> some View {
        let lifted = ctl.draggingID == id
        return LessonCard(lesson: l, now: now)
            // Карточка берёт ровно свою высоту (иначе цветная полоска растягивается на весь список).
            .fixedSize(horizontal: false, vertical: true)
            .overlay(
                HoldAndDrag(
                    onBegan: { ctl.begin(id) },
                    onMoved: { dy, fy in ctl.drag(translation: dy, fingerY: fy) },
                    onEnded: { finish() }
                )
            )
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: LessonHeightKey.self, value: [id: g.size.height])
                }
            )
            .scaleEffect(lifted ? 1.035 : 1)
            .shadow(color: Color.black.opacity(lifted ? 0.35 : 0), radius: lifted ? 16 : 0, y: lifted ? 8 : 0)
            .animation(.spring(response: 0.26, dampingFraction: 0.72), value: lifted)
            .offset(y: y)
            .animation(lifted ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: y)
            .zIndex(lifted ? 10 : 0)
    }

    private func finish() {
        guard let final = ctl.end() else { return }
        guard final.count == lessons.count, Set(final) == Set(ids) else { return }
        model.setLessonOrder(final, for: date, original: ids.sorted())
    }
}
