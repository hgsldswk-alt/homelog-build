import SwiftUI

enum Palette {
    static let green = Color(rgb: 0x2F6B4F)
    static let forest = Color(rgb: 0x204B38)
    static let paper = Color(rgb: 0xF7F4EE)
    static let ink = Color(rgb: 0x222D26)
    static let muted = Color(rgb: 0x5F6D61)
    static let clay = Color(rgb: 0xD9774B)
    static let mustard = Color(rgb: 0xE3B448)
    static let blue = Color(rgb: 0x8FA9C4)
    static let brick = Color(rgb: 0xB8503F)
    static let mist = Color(rgb: 0xE4EEE5)
    static let line = Color(rgb: 0xEFECE5)

    static func forItem(_ kind: ItemKind) -> Color {
        switch kind {
        case .appliance: green
        case .filter: blue
        case .bulb: mustard
        case .paint: clay
        }
    }
    static func forRecord(_ kind: RecordKind) -> Color {
        switch kind {
        case .maintenance: green
        case .repair: clay
        case .expense: blue
        }
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

extension View {
    func card(radius: CGFloat = 18) -> some View {
        background(.white, in: RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Palette.line, lineWidth: 1).allowsHitTesting(false) }
            .shadow(color: Palette.forest.opacity(0.07), radius: 12, x: 0, y: 4)
    }

    func page() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
    }
}

struct TintedIcon: View {
    let name: String
    var color = Palette.green
    var size: CGFloat = 39

    var body: some View {
        Image(systemName: name).font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(color == Palette.green ? Palette.green : Palette.ink)
            .frame(width: size, height: size)
            .background(color.opacity(0.20), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}

struct ActionButton: View {
    let title: String
    let icon: String
    let id: String
    var primary = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.bold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 52)
                .padding(.horizontal, 8)
                .foregroundStyle(primary ? .white : Palette.forest)
                .background(primary ? Palette.green : Palette.mist, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct IconButton: View {
    let label: String
    let icon: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(Palette.mist, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.forest)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

struct IconRow: View {
    let title: String
    var subtitle = ""
    let icon: String
    var color = Palette.green
    var chevron = true

    var body: some View {
        HStack(spacing: 12) {
            TintedIcon(name: icon, color: color)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(Palette.muted) }
            }
            Spacer(minLength: 4)
            if chevron { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Palette.green).accessibilityHidden(true) }
        }
        .frame(minHeight: 54)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
    }
}

struct IconTile: View {
    let title: String
    let icon: String
    let color: Color
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                TintedIcon(name: icon, color: color, size: 34)
                Text(title).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                    .foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 78)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .card(radius: 14)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct SectionTitle: View {
    let title: String
    var detail = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 5)
            if !detail.isEmpty { Text(detail).font(.caption.weight(.semibold)).foregroundStyle(Palette.muted) }
        }
    }
}

struct StatusPill: View {
    let title: String
    var color = Palette.green

    var body: some View {
        Text(title).font(.caption.weight(.semibold))
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(color.opacity(0.15), in: Capsule()).foregroundStyle(Palette.ink)
    }
}

struct EmptyIllustration: View {
    let title: String
    let image: String

    var body: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .bottom) {
                Image(image).resizable().scaledToFit()
                    .frame(width: 76, height: 76)
                    .accessibilityHidden(true)
                HStack(spacing: 0) {
                    Image("emptyStateCalendarSticker").resizable().scaledToFit()
                        .frame(width: 25, height: 25)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Image("emptyStateWrenchSticker").resizable().scaledToFit()
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                }
                .frame(width: 132)
                .padding(.bottom, 4)
            }
            Text(title).font(.subheadline).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }
}

struct HeroCard: View {
    let task: CareTask
    let today: CivilDay
    let room: String
    let monthCompleted: Bool
    var editable = true
    let complete: () -> Void
    let more: () -> Void
    let add: () -> Void

    private var delta: Int { today.days(until: task.due) }

    private var dueColors: (fill: Color, text: Color) {
        switch delta {
        case ..<0: (Color(rgb: 0xF8DCCF), Palette.brick)
        case 0: (Color(rgb: 0xF6D9A8), Color(rgb: 0x8A5A0B))
        default: (Palette.mist, Palette.forest)
        }
    }

    private var monthlyBadge: some View {
        HStack(spacing: 4) {
            Image("milestoneRosette").resizable().scaledToFit()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(L.t("monthly.completed"))
                .font(.caption.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Palette.mist, in: Capsule())
        .foregroundStyle(Palette.forest)
    }

    var body: some View {
        HStack(spacing: 3) {
            VStack(alignment: .leading, spacing: 6) {
                if monthCompleted { monthlyBadge }
                Label(L.t("next"), systemImage: "calendar")
                    .font(.caption.weight(.semibold)).foregroundStyle(Palette.mist)
                Text(task.title).font(.title3.bold()).foregroundStyle(.white)
                if !monthCompleted {
                    let colors = dueColors
                    Text(delta == 0 ? L.t("due.today") : L.f(delta < 0 ? "overdue.days" : "due.days", abs(delta)))
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(colors.fill, in: Capsule())
                        .foregroundStyle(colors.text)
                }
                Text(task.due.formatted + " · " + room)
                    .font(.caption2).foregroundStyle(Palette.mist)
                HStack(spacing: 0) {
                    Button(action: complete) {
                        Label(L.t("complete"), systemImage: "checkmark").font(.subheadline.bold())
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("complete-next").disabled(!editable)
                    Button(action: more) {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(L.t("task.options")).accessibilityIdentifier("next-options")
                }
                .foregroundStyle(.white)
            }
            Spacer(minLength: 0)
            TaskArt(title: task.title, art: task.art)
                .padding(.bottom, 52)
        }
        .padding(.horizontal, 15).padding(.vertical, 14)
        .background(LinearGradient(colors: [Palette.forest, Color(rgb: 0x487A59)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            Button(action: add) {
                Image(systemName: "plus").font(.title2.bold())
                .frame(width: 48, height: 48)
                .foregroundStyle(.white)
                .background(Palette.green, in: Circle())
                .overlay { Circle().strokeBorder(Palette.paper, lineWidth: 3).allowsHitTesting(false) }
                .contentShape(Circle())
            }.buttonStyle(.plain).accessibilityLabel(L.t("add.entry")).accessibilityIdentifier("quick-log")
                .disabled(!editable)
                .padding(.trailing, 14).padding(.bottom, 12)
        }
        .shadow(color: Palette.forest.opacity(0.10), radius: 9, x: 0, y: 4)
    }
}


struct TaskArt: View {
    let title: String
    var art: String? = nil

    static let all = ["taskFilter", "taskSmoke", "taskGutter", "taskHeater", "taskBulb", "taskPaint", "taskPlumbing",
                      "taskAppliance", "taskLawn", "taskWindow", "taskPest", "taskGarage", "taskChimney", "taskWater", "taskPool", "taskTools"]

    static func asset(for title: String, art: String? = nil) -> String {
        if let art, all.contains(art) { return art }
        let text = title.lowercased()
        let table: [(String, [String])] = [
            ("taskAppliance", ["dryer", "washer", "washing", "fridge", "refrigerator", "dishwasher", "lint", "coil", "烘干", "烘乾", "洗衣机", "洗衣機", "冰箱", "洗碗", "乾燥機", "洗濯機", "冷蔵庫", "食洗機"]),
            ("taskWater", ["water filter", "softener", "purifier", "reverse osmosis", "净水", "淨水", "软水", "軟水", "滤芯", "濾芯", "浄水"]),
            ("taskPool", ["pool", "hot tub", "泳池", "游泳池", "プール"]),
            ("taskLawn", ["lawn", "mow", "yard", "garden", "sprinkler", "hedge", "草坪", "除草", "割草", "花园", "花園", "庭院", "芝", "庭"]),
            ("taskWindow", ["window", "caulk", "weatherstrip", "seal", "door seal", "窗", "密封", "封条", "封條", "網戸", "窓", "コーキング"]),
            ("taskPest", ["pest", "termite", "ants", "bug", "mouse", "rodent", "除虫", "除蟲", "白蚁", "白蟻", "蚂蚁", "螞蟻", "害虫", "防虫", "シロアリ"]),
            ("taskGarage", ["garage", "opener", "车库", "車庫", "ガレージ", "シャッター"]),
            ("taskChimney", ["chimney", "fireplace", "wood stove", "壁炉", "壁爐", "烟囱", "煙囪", "暖炉", "煙突"]),
            ("taskSmoke", ["smoke", "alarm", "detector", "烟雾", "煙霧", "报警", "警報", "火災", "煙"]),
            ("taskFilter", ["filter", "hvac", "air con", "a/c", "滤网", "濾網", "空调", "冷氣", "空調", "フィルター", "エアコン"]),
            ("taskGutter", ["gutter", "roof", "leaves", "排水沟", "雨水", "屋顶", "屋頂", "雨どい", "雨樋", "落ち葉"]),
            ("taskHeater", ["water heater", "heater", "boiler", "tank", "热水器", "熱水器", "锅炉", "給湯", "ボイラー"]),
            ("taskBulb", ["bulb", "light", "lamp", "灯泡", "燈泡", "灯", "燈", "電球", "照明"]),
            ("taskPaint", ["paint", "touch up", "油漆", "刷漆", "补漆", "補漆", "塗装", "ペンキ"]),
            ("taskPlumbing", ["drain", "pipe", "sink", "plumb", "leak", "faucet", "下水", "水管", "水槽", "漏水", "排水", "配管", "蛇口"])
        ]
        return table.first { $0.1.contains { text.contains($0) } }?.0 ?? "taskTools"
    }

    var body: some View {
        Image(Self.asset(for: title, art: art))
            .resizable()
            .scaledToFit()
            .padding(9)
            .frame(width: 104, height: 104)
            .background(Color(rgb: 0xFFF6E3), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.55), lineWidth: 2) }
            .shadow(color: .black.opacity(0.14), radius: 6, x: 0, y: 3)
            .accessibilityHidden(true)
    }
}
