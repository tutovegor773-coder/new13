import Foundation

struct ResolvedLesson: Identifiable, Hashable {
    var number: Int
    var subject: String
    var teacher: String
    var room: String
    var start: Date
    var end: Date
    var changed: Bool
    var baseID: UUID?
    /// Номер урока в исходном расписании (не меняется при перестановке — нужен как стабильный идентификатор).
    var origNumber: Int = 0
    var id: Int { number }
    var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
}

struct DayPlan {
    var date: Date
    var title: String
    var lessons: [ResolvedLesson]
}

enum Phase {
    case lesson(current: ResolvedLesson, next: ResolvedLesson?)
    case breakTime(next: ResolvedLesson, beforeSchool: Bool)
    case finished
    case noLessons(reason: String)
}

struct Snapshot {
    var phase: Phase
    var today: [ResolvedLesson]
    var upcoming: DayPlan?      // ближайший учебный день после сегодняшнего
}

struct ScheduleEngine {
    let data: PlannerData

    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4      // нумерация недель по ISO
        return c
    }

    /// 1 = понедельник … 7 = воскресенье
    func weekday(of date: Date) -> Int {
        let w = cal.component(.weekday, from: date)
        return (w + 5) % 7 + 1
    }

    func weekStart(of date: Date) -> Date {
        let day = cal.startOfDay(for: date)
        return cal.date(byAdding: .day, value: -(weekday(of: day) - 1), to: day) ?? day
    }

    func isOddWeek(_ date: Date) -> Bool {
        var odd = cal.component(.weekOfYear, from: date) % 2 == 1
        if data.swapParity { odd.toggle() }
        return odd
    }

    /// Расписание, загруженное на конкретную дату (самое новое из включённых).
    func oneDaySet(on date: Date) -> ScheduleSet? {
        data.daySchedules[DayKey.string(date)]?.last(where: { $0.enabled })
    }

    /// Постоянные уроки дня недели: берётся самое новое включённое расписание, где этот день есть,
    /// а ручные правки (по номеру урока) накладываются сверху.
    func permanentLessons(weekday wd: Int) -> [Lesson] {
        var res: [Lesson] = []
        for s in data.schedules.reversed() where s.enabled {
            let ls = s.lessons.filter { $0.weekday == wd }
            if !ls.isEmpty { res = ls; break }
        }
        let manual = data.lessons.filter { $0.weekday == wd }
        if manual.isEmpty { return res }
        res.removeAll { r in manual.contains { $0.number == r.number && ($0.week == .both || $0.week == r.week) } }
        return res + manual
    }

    func dayOff(on date: Date) -> DayOff? {
        let d = cal.startOfDay(for: date)
        return data.daysOff.first { cal.startOfDay(for: $0.start) <= d && d <= cal.startOfDay(for: $0.end) }
    }

    /// Уроки на дату с учётом чётной/нечётной недели, замен, отмен и каникул.
    func lessons(on date: Date) -> [ResolvedLesson] {
        let day = cal.startOfDay(for: date)
        if dayOff(on: day) != nil { return [] }
        let wd = weekday(of: day)
        let odd = isOddWeek(day)
        let base: [Lesson]
        if let one = oneDaySet(on: day) {
            base = one.lessons
        } else {
            base = permanentLessons(weekday: wd).filter { l in
                !data.alternatingWeeks || l.week == .both || (l.week == .odd) == odd
            }
        }
        let reps = data.replacements.filter { cal.isDate($0.date, inSameDayAs: day) }
        var numbers = Set(base.map { $0.number })
        numbers.formUnion(reps.map { $0.number })

        var result: [ResolvedLesson] = []
        for n in numbers.sorted() {
            guard let bell = data.bells.first(where: { $0.number == n }) else { continue }
            var subject = "", teacher = "", room = ""
            var changed = false
            let b = base.first(where: { $0.number == n })
            if let b {
                subject = b.subject; teacher = b.teacher; room = b.room
            }
            if let r = reps.first(where: { $0.number == n }) {
                if r.cancelled { continue }
                if let s = r.subject, !s.isEmpty { subject = s }
                if let t = r.teacher, !t.isEmpty { teacher = t }
                if let rm = r.room, !rm.isEmpty { room = rm }
                changed = true
            }
            guard !subject.isEmpty,
                  let s = cal.date(byAdding: .minute, value: bell.startMinutes, to: day),
                  let e = cal.date(byAdding: .minute, value: bell.endMinutes, to: day) else { continue }
            result.append(ResolvedLesson(number: n, subject: subject, teacher: teacher, room: room,
                                         start: s, end: e, changed: changed, baseID: b?.id, origNumber: n))
        }
        result.sort { $0.start < $1.start }
        return applyManualOrder(result, day: day)
    }

    /// Ручная перестановка уроков на конкретный день: урок занимает «место» (номер и время звонка) того,
    /// на чьё место его поставили. Если расписание дня изменилось и порядок больше не подходит — он игнорируется.
    private func applyManualOrder(_ slots: [ResolvedLesson], day: Date) -> [ResolvedLesson] {
        guard slots.count > 1,
              let order = data.dayOrders[DayKey.string(day)],
              order.count == slots.count,
              Set(order) == Set(slots.map { $0.origNumber }) else { return slots }
        var byOrig: [Int: ResolvedLesson] = [:]
        for l in slots { byOrig[l.origNumber] = l }
        var out: [ResolvedLesson] = []
        for (i, n) in order.enumerated() {
            guard var l = byOrig[n] else { return slots }
            l.number = slots[i].number
            l.start = slots[i].start
            l.end = slots[i].end
            out.append(l)
        }
        return out
    }

    func phase(at now: Date) -> Phase {
        let today = lessons(on: now)
        guard let first = today.first else { return .noLessons(reason: reason(for: now)) }
        if let cur = today.first(where: { $0.start <= now && now < $0.end }) {
            let next = today.first(where: { $0.start >= cur.end })
            return .lesson(current: cur, next: next)
        }
        if let next = today.first(where: { $0.start > now }) {
            return .breakTime(next: next, beforeSchool: now < first.start)
        }
        return .finished
    }

    func upcoming(after date: Date) -> DayPlan? {
        let start = cal.startOfDay(for: date)
        for offset in 1...21 {
            guard let d = cal.date(byAdding: .day, value: offset, to: start) else { continue }
            let ls = lessons(on: d)
            if !ls.isEmpty {
                return DayPlan(date: d, title: offset == 1 ? "Завтра" : Self.dayTitle(d), lessons: ls)
            }
        }
        return nil
    }

    func snapshot(at now: Date) -> Snapshot {
        Snapshot(phase: phase(at: now), today: lessons(on: now), upcoming: upcoming(after: now))
    }

    /// Моменты, в которые виджету нужно сменить состояние (начало/конец уроков, полночь).
    func boundaries(from now: Date, days: Int) -> [Date] {
        var set = Set<Date>()
        let start = cal.startOfDay(for: now)
        for offset in 0..<days {
            guard let day = cal.date(byAdding: .day, value: offset, to: start) else { continue }
            if offset > 0 { set.insert(day) }
            for l in lessons(on: day) { set.insert(l.start); set.insert(l.end) }
        }
        return set.filter { $0 > now }.sorted()
    }

    private func reason(for date: Date) -> String {
        if let off = dayOff(on: date) { return off.title.isEmpty ? "Выходной" : off.title }
        let wd = weekday(of: date)
        if wd >= 6 && permanentLessons(weekday: wd).isEmpty { return "Выходной" }
        return "Сегодня уроков нет"
    }

    static func dayTitle(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EEEE, d MMMM"
        return f.string(from: d).capitalizedFirst
    }
}
