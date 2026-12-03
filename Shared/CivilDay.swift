import Foundation

struct CivilDay: Hashable, Comparable, Codable {
    private static let math: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private let midnight: Date

    init(_ date: Date = Date(), calendar: Calendar = .current) {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        midnight = Self.math.date(from: local.dateComponents([.year, .month, .day], from: date))!
    }

    private init(utc: Date) { midnight = utc }

    init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              let date = Self.math.date(from: DateComponents(year: year, month: month, day: day)),
              Self.math.component(.day, from: date) == day else { return nil }
        midnight = date
    }

    var year: Int { Self.math.component(.year, from: midnight) }
    var month: Int { Self.math.component(.month, from: midnight) }
    var day: Int { Self.math.component(.day, from: midnight) }
    var components: DateComponents { Self.math.dateComponents([.year, .month, .day], from: midnight) }
    var date: Date {
        Calendar(identifier: .gregorian).date(from: components) ?? midnight
    }
    var formatted: String { date.formatted(date: .abbreviated, time: .omitted) }

    func adding(_ component: Calendar.Component, _ count: Int) -> Self {
        if let date = Self.math.date(byAdding: component, value: count, to: midnight),
           (1...9999).contains(Self.math.component(.year, from: date)) {
            return Self(utc: date)
        }
        return self
    }

    func days(until other: Self) -> Int { Self.math.dateComponents([.day], from: midnight, to: other.midnight).day ?? 0 }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.midnight < rhs.midnight }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        let fields = value.split(separator: "-").compactMap { Int($0) }
        guard fields.count == 3, let day = Self(year: fields[0], month: fields[1], day: fields[2]),
              day.iso == value else { throw HomeError.invalid }
        self = day
    }

    private var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(iso)
    }
}
