import Foundation

struct WarrantyDeadline: Identifiable, Equatable {
    let item: ArchiveItem
    let expires: CivilDay
    var id: UUID { item.id }

    static func upcoming(in items: [ArchiveItem], from today: CivilDay, days: Int = 30) -> [Self] {
        items.compactMap { item in
            guard !item.archived, let end = item.warranty, (0...days).contains(today.days(until: end)) else { return nil }
            return Self(item: item, expires: end)
        }.sorted { ($0.expires, $0.item.name, $0.id.uuidString) < ($1.expires, $1.item.name, $1.id.uuidString) }
    }

    var reminderDays: [CivilDay] { [expires.adding(.day, -7), expires] }
}

struct CareCalendarEvent: Identifiable, Equatable {
    enum Kind: String { case planned, forecast, completed, warranty, project }
    let kind: Kind
    let day: CivilDay
    let subject: UUID
    let title: String
    var projectID: UUID? = nil
    var id: String { "\(kind.rawValue)-\(subject)-\(day.year)-\(day.month)-\(day.day)" }

    static func month(_ month: CivilDay, home: UUID, archive: Archive, today: CivilDay) -> [Self] {
        guard let first = CivilDay(year: month.year, month: month.month, day: 1) else { return [] }
        let days = Calendar(identifier: .gregorian).range(of: .day, in: .month, for: first.date)?.count ?? 31
        let last = first.adding(.day, days - 1)
        let range = first...last
        var events: [Self] = []
        for task in archive.tasks where task.homeID == home && task.enabled {
            if range.contains(task.due) {
                events.append(.init(kind: .planned, day: task.due, subject: task.id, title: task.title))
            }
            let base = max(today, task.due)
            guard base < last, task.cycle.valid else { continue }
            if task.cycle.unit == .day || task.cycle.unit == .week {
                let stride = task.cycle.count * (task.cycle.unit == .day ? 1 : 7)
                let offset = max(1, (base.days(until: first) + stride - 1) / stride)
                var date = base.adding(.day, offset * stride)
                while range.contains(date) && date > base {
                    events.append(.init(kind: .forecast, day: date, subject: task.id, title: task.title))
                    let next = date.adding(.day, stride)
                    guard next > date else { break }
                    date = next
                }
            } else {
                var date = task.cycle.next(after: base)
                var previous = base
                while date > previous && date <= last {
                    if range.contains(date) {
                        events.append(.init(kind: .forecast, day: date, subject: task.id, title: task.title))
                    }
                    previous = date
                    date = task.cycle.next(after: date)
                }
            }
        }
        for entry in archive.log where entry.homeID == home && entry.kind == .maintenance && range.contains(entry.day) {
            events.append(.init(kind: .completed, day: entry.day, subject: entry.id, title: entry.title))
        }
        for item in archive.items where item.homeID == home && !item.archived {
            if let end = item.warranty, range.contains(end) {
                events.append(.init(kind: .warranty, day: end, subject: item.id, title: item.name))
            }
        }
        let projects = Set(archive.projects.filter { $0.homeID == home && $0.status == .active }.map(\.id))
        for task in archive.projectTasks where projects.contains(task.projectID) && task.done == nil {
            if let date = task.due, range.contains(date) {
                events.append(.init(kind: .project, day: date, subject: task.id, title: task.title, projectID: task.projectID))
            }
        }
        for milestone in archive.projectMilestones where projects.contains(milestone.projectID) && milestone.actual == nil {
            if range.contains(milestone.planned) {
                events.append(.init(kind: .project, day: milestone.planned, subject: milestone.id, title: milestone.title, projectID: milestone.projectID))
            }
        }
        return events.sorted { ($0.day, $0.title, $0.kind.rawValue, $0.subject.uuidString) < ($1.day, $1.title, $1.kind.rawValue, $1.subject.uuidString) }
    }
}

enum HomeService: String, Codable, CaseIterable, Hashable, Identifiable {
    case plumbing, climate, electrical, appliance, exterior, general
    var id: Self { self }
    var title: String { L.t("trade." + rawValue) }
    var icon: String {
        switch self {
        case .plumbing: "drop"
        case .climate: "fan"
        case .electrical: "bolt"
        case .appliance: "washer"
        case .exterior: "house"
        case .general: "wrench.adjustable"
        }
    }
    var terms: [String] {
        switch self {
        case .plumbing: ["leak", "plumb", "pipe", "drain", "faucet", "tap", "漏水", "水管", "水龙头", "水龍頭", "排水", "水漏れ", "蛇口"]
        case .climate: ["hvac", "filter", "furnace", "air condition", "heat pump", "空调", "空調", "滤网", "濾網", "エアコン", "フィルター"]
        case .electrical: ["electric", "outlet", "breaker", "spark", "socket", "跳闸", "跳閘", "插座", "火花", "ブレーカー", "コンセント"]
        case .appliance: ["washer", "washing machine", "dishwasher", "refrigerator", "fridge", "appliance", "洗衣机", "洗衣機", "冰箱", "家电", "家電", "冷蔵庫", "洗濯機"]
        case .exterior: ["roof", "gutter", "siding", "yard", "屋顶", "屋頂", "檐沟", "簷溝", "屋根", "雨どい"]
        case .general: []
        }
    }

    func matches(_ input: String) -> Bool { terms.contains { input.localizedCaseInsensitiveContains($0) } }
}

struct CareSuggestion: Identifiable, Equatable {
    enum Action: Equatable { case maintenance(Cycle), project }
    let key: String
    let action: Action
    let day: CivilDay
    var device: ArchiveItem? = nil
    var id: String { key + (device?.id.uuidString ?? "") }
    var title: String { device.map { L.f(key + ".device", $0.name) } ?? L.t(key) }
    var detail: String { L.t(key + ".note") }

    static func recommendations(house: House, archive: Archive, today: CivilDay,
                                region: TemplateRegion, focus: HomeService?) -> [Self] {
        var result: [Self] = []
        let care = archive.tasks.filter { $0.homeID == house.id }
        let projects = archive.projects.filter { $0.homeID == house.id && $0.status == .active }
        func add(_ key: String, _ trade: HomeService, _ action: Action, _ day: CivilDay, item: ArchiveItem? = nil) {
            guard focus == nil || focus == trade else { return }
            let value = Self(key: "suggest." + key, action: action, day: day, device: item)
            switch action {
            case .maintenance:
                guard !care.contains(where: { $0.title == value.title || (item != nil && $0.deviceID == item?.id) }) else { return }
            case .project:
                guard !projects.contains(where: { $0.name == value.title }) else { return }
            }
            result.append(value)
        }
        add("leak", .plumbing, .maintenance(Cycle(unit: .month, count: 3)), today)
        add("alarm", .electrical, .maintenance(Cycle(unit: .month)), today)
        let summer = Cycle(unit: .season, months: region == .japan ? [5, 9] : [4, 10])
        for item in archive.items where item.homeID == house.id && !item.archived {
            if item.kind == .filter || (item.kind == .appliance && HomeService.climate.matches(item.name)) {
                add("filter", .climate, .maintenance(Cycle(unit: .month, count: 3)), today, item: item)
            }
        }
        add("vent", .climate, .maintenance(summer), summer.next(after: today.adding(.day, -1)))
        if house.building == .detached {
            let exterior = Cycle(unit: .season, months: region == .japan ? [5, 10] : [4, 11])
            add("gutter", .exterior, .maintenance(exterior), exterior.next(after: today.adding(.day, -1)))
            add("drainage", .exterior, .project, today)
        }
        let leaks = archive.log.filter { $0.homeID == house.id && $0.kind == .repair &&
            (0...365).contains($0.day.days(until: today)) && HomeService.plumbing.matches($0.title) }
        if leaks.count >= 2 { add("plumbing", .plumbing, .project, today) }
        if house.building == .apartment || focus == .general { add("draft", .general, .project, today) }
        return result
    }
}

enum FaultAdvice: String, CaseIterable, Hashable, Identifiable {
    case gas, electrical, plumbing, climate, appliance, exterior, unknown
    var id: Self { self }
    var title: String { L.t("fault." + rawValue) }
    var guidance: String { L.t("fault." + rawValue + ".note") }
    var urgent: Bool { self == .gas || self == .electrical }

    static func resolve(text: String, photoText: String = "", selected: Self? = nil, appliance: String? = nil) -> Self {
        let evidence = text + " " + photoText
        let hazards = ["gas leak", "smell of gas", "gas smell", "carbon monoxide", "煤气", "燃气泄漏", "瓦斯", "一氧化碳", "ガス臭", "ガス漏れ", "一酸化炭素"]
        if hazards.contains(where: { evidence.localizedCaseInsensitiveContains($0) }) || selected == .gas { return .gas }
        if HomeService.electrical.matches(evidence) || selected == .electrical { return .electrical }
        if let selected { return selected }
        let categories: [(HomeService, Self)] = [(.plumbing, .plumbing), (.climate, .climate), (.appliance, .appliance), (.exterior, .exterior)]
        if let match = categories.first(where: { $0.0.matches(evidence) }) { return match.1 }
        if let appliance { return HomeService.climate.matches(appliance) ? .climate : .appliance }
        return .unknown
    }
}
