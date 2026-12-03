import SwiftUI
import UIKit

struct ArchiveView: View {
    @EnvironmentObject private var model: HomeModel
    @State private var search = ""
    @FocusState private var searching: Bool

    private var results: [ArchiveItem] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return model.items.filter { item in
            ([item.name, model.archive.roomName(item.roomID)] + Array(item.fields.values) + (item.extraRoomIDs ?? []).map { model.archive.roomName($0) })
                .contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(L.t("house.archive")).font(.largeTitle.bold()).foregroundStyle(Palette.ink)
                    Spacer()
                    IconButton(label: L.t("settings"), icon: "gearshape", id: "archive-settings") { model.present(.settings) }
                }
                ActionButton(title: L.t("export.pdf"), icon: "doc.text", id: "export-pdf") { model.feature(.pdf, panel: .pdf) }
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                    TextField(L.t("search.archive"), text: $search).focused($searching).submitLabel(.search)
                        .accessibilityIdentifier("archive-search")
                    if !search.isEmpty {
                        IconButton(label: L.t("clear"), icon: "xmark", id: "clear-search") { search = ""; searching = false }
                    }
                }.frame(minHeight: 46).padding(.horizontal, 12).card(radius: 13)
                if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    categories
                    SectionTitle(title: L.t("rooms"))
                    if model.rooms.isEmpty { EmptyIllustration(title: L.t("rooms.empty"), image: "emptyRoomDoor") }
                    RoomTiles()
                    ActionButton(title: L.t("add.room"), icon: "plus", id: "archive-add-room", primary: false) { model.present(.room(nil)) }
                        .disabled(!model.canEdit)
                    Button { model.present(.card(false)) } label: {
                        IconRow(title: L.t("share.card"), icon: "square.and.arrow.up", color: Palette.blue)
                    }.buttonStyle(.plain).card().accessibilityIdentifier("share-archive-card")
                } else if results.isEmpty {
                    EmptyIllustration(title: L.t("search.empty"), image: "emptyArchiveSearch")
                } else {
                    ForEach(results) { item in ItemRow(item: item) }
                }
            }.page()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var categories: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
            IconTile(title: L.t("devices"), icon: ItemKind.appliance.icon, color: Palette.green, id: "archive-devices") { model.go(.browse(.appliance)) }
            IconTile(title: L.t("paint"), icon: ItemKind.paint.icon, color: Palette.clay, id: "archive-paint") { model.go(.paint) }
            IconTile(title: L.t("supplies"), icon: "lightbulb", color: Palette.blue, id: "archive-supplies") { model.go(.supplies) }
            IconTile(title: L.t("warranty"), icon: "shield", color: Palette.mustard, id: "archive-warranty") { model.go(.warranty) }
        }
    }
}

struct RoomTiles: View {
    @EnvironmentObject private var model: HomeModel
    @State private var chosen: Room?

    var body: some View {
        VStack(spacing: 9) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                ForEach(model.rooms) { room in
                    IconTile(title: room.name, icon: RoomStyle.icon(room.name), color: RoomStyle.color(room.name),
                             id: "room-" + room.id.uuidString) { chosen = chosen?.id == room.id ? nil : room }
                }
            }
            if let id = chosen?.id, let room = model.rooms.first(where: { $0.id == id }) {
                HStack {
                    SectionTitle(title: room.name)
                    TextButton(title: L.t("edit"), id: "edit-room") { model.present(.room(room)) }.disabled(!model.canEdit)
                }
                ForEach(model.items.filter { $0.roomID == room.id || ($0.extraRoomIDs ?? []).contains(room.id) }) { item in
                    ItemRow(item: item)
                }
            }
        }
    }
}

struct RoomList: View {
    @EnvironmentObject private var model: HomeModel
    var body: some View {
        ScrollView {
            VStack(spacing: 13) {
                RoomTiles()
                ActionButton(title: L.t("add.room"), icon: "plus", id: "add-room") { model.present(.room(nil)) }
                    .disabled(!model.canEdit)
            }.page()
        }.background(Palette.paper).navigationTitle(L.t("rooms")).navigationBarTitleDisplayMode(.inline)
            .homeBack(L.t("house.archive"))
    }
}

struct ItemList: View {
    @EnvironmentObject private var model: HomeModel
    let title: String
    var kind: ItemKind? = nil
    var warrantyOnly = false
    var suppliesOnly = false

    private var matches: [ArchiveItem] {
        model.items.filter { item in
            if let kind { return item.kind == kind }
            if warrantyOnly { return item.warranty != nil }
            if suppliesOnly { return item.kind == .filter || item.kind == .bulb }
            return true
        }.sorted {
            if warrantyOnly {
                let left = $0.archived ? 2 : ($0.warranty.map { $0 < model.day } == true ? 1 : 0)
                let right = $1.archived ? 2 : ($1.warranty.map { $0 < model.day } == true ? 1 : 0)
                if left != right { return left < right }
                if let lhs = $0.warranty, let rhs = $1.warranty, lhs != rhs { return lhs < rhs }
            }
            return ($0.archived ? 1 : 0, $0.name) < ($1.archived ? 1 : 0, $1.name)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if matches.isEmpty { EmptyIllustration(title: L.t("archive.empty"), image: "emptyArchiveFolder") }
                ForEach(matches) { ItemRow(item: $0, showWarranty: warrantyOnly) }
                if let kind {
                    ActionButton(title: L.t("add.item"), icon: "plus", id: "add-" + kind.rawValue) { model.newItem(kind) }
                        .disabled(!model.canEdit)
                }
                if warrantyOnly && !model.state.notifications && !model.notificationsDenied && !model.warranties.isEmpty {
                    ActionButton(title: L.t("warranty.enable"), icon: "bell", id: "enable-warranty-notifications", primary: false) {
                        Task { await model.setNotifications(true) }
                    }.disabled(model.permissionInProgress)
                }
                if suppliesOnly {
                    ActionButton(title: L.t("add.filter"), icon: ItemKind.filter.icon, id: "add-filter") { model.newItem(.filter) }
                        .disabled(!model.canEdit)
                    ActionButton(title: L.t("add.bulb"), icon: ItemKind.bulb.icon, id: "add-bulb", primary: false) { model.newItem(.bulb) }
                        .disabled(!model.canEdit)
                }
            }.page()
        }.background(Palette.paper).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .homeBack(L.t("house.archive"))
    }
}

struct ItemRow: View {
    @EnvironmentObject private var model: HomeModel
    let item: ArchiveItem
    var showWarranty = false

    var body: some View {
        let room = model.archive.roomName(item.roomID)
        let detail = showWarranty ? (item.warranty?.formatted ?? "") : [item[.model], item[.size], item[.code]]
            .first { !$0.isEmpty } ?? room
        Button { model.go(.device(item.id)) } label: {
            IconRow(title: item.name, subtitle: item.archived ? L.t("archived") + " · " + detail : detail,
                    icon: item.kind.icon, color: Palette.forItem(item.kind))
        }.buttonStyle(.plain).card().accessibilityIdentifier("item-" + item.kind.rawValue + "-" + item.id.uuidString)
    }
}

struct DeviceView: View {
    @EnvironmentObject private var model: HomeModel
    let id: UUID
    @State private var showAllFields = false

    var body: some View {
        Group {
            if let item = model.archive.items.first(where: { $0.id == id }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        heading(item)
                        SectionTitle(title: L.t("device.archive"))
                        fields(item)
                        Button { model.go(.deviceLog(id)) } label: {
                            SectionTitle(title: L.t("repair.history"), detail: L.t("all.entries"))
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("device-all-records")
                        ForEach(model.archive.log.filter { $0.deviceID == id }.sorted { $0.day > $1.day }) { entry in
                            EntryRow(entry: entry)
                        }
                    }.page()
                }.safeAreaInset(edge: .bottom, spacing: 0) {
                    ActionButton(title: L.t("add.repair"), icon: "plus", id: "device-add-entry") {
                        model.present(.entry(LogEntry(homeID: item.homeID, roomID: item.roomID, deviceID: item.id)))
                    }.disabled(!model.canEditHome(item.homeID)).padding(.horizontal, 20).padding(.vertical, 7)
                        .background { Palette.paper.ignoresSafeArea(edges: .bottom) }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        TextButton(title: L.t("edit"), id: "edit-item") { model.present(.item(item)) }
                            .disabled(!model.canEditHome(item.homeID))
                    }
                }
            }
        }
        .background(Palette.paper)
        .navigationTitle(L.t("device.detail")).navigationBarTitleDisplayMode(.inline)
        .homeBack(L.t("archive"))
    }

    private func heading(_ item: ArchiveItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 7) {
                Text(item.name).font(.largeTitle.bold()).foregroundStyle(Palette.ink)
                Label([model.archive.roomName(item.roomID), item[.location]].filter { !$0.isEmpty }.joined(separator: " · "),
                      systemImage: "mappin")
                    .font(.caption).foregroundStyle(Palette.muted)
                if item.archived { StatusPill(title: L.t("archived"), color: Palette.clay) }
            }
            if item.kind == .paint {
                RoundedRectangle(cornerRadius: 16).fill(Color(rgb: item.color)).frame(height: 105)
            } else if let media = model.archive.media.first(where: { item.media.contains($0.id) && UIImage(data: $0.bytes) != nil }),
                      let image = UIImage(data: media.bytes) {
                GeometryReader { geometry in
                    Image(uiImage: image).resizable().scaledToFill().frame(width: geometry.size.width, height: 137)
                }.frame(height: 137)
                    .clipShape(RoundedRectangle(cornerRadius: 16)).overlay(alignment: .bottomLeading) { nameplateLabel }
                    .accessibilityLabel(L.t("nameplate"))
            } else if item.kind == .appliance {
                Image("applianceAirConditioner").resizable().scaledToFit()
                    .frame(maxWidth: 140, maxHeight: 80)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
            }
        }
    }

    private var nameplateLabel: some View {
        Label(L.t("nameplate"), systemImage: "camera")
            .font(.caption.bold()).padding(8).foregroundStyle(.white)
            .background(Palette.ink.opacity(0.88), in: RoundedRectangle(cornerRadius: 8))
            .padding(8)
    }

    private func fields(_ item: ArchiveItem) -> some View {
        let primary: [ItemField] = item.kind == .appliance ? [.model, .size] : item.kind.fields
        let extra = item.kind.fields.filter { !primary.contains($0) && !item[$0].isEmpty }
        let hasMore = !extra.isEmpty || item.purchase != nil || item.installed != nil || !item.media.isEmpty
        return VStack(spacing: 0) {
            ForEach(primary.filter { !item[$0].isEmpty }) { field in
                copyRow(field.title, item[field], id: field.rawValue)
            }
            if let warranty = item.warranty { copyRow(L.t("warranty"), warranty.formatted, id: "warranty") }
            if let parent = model.archive.items.first(where: { $0.id == item.deviceID }) {
                copyRow(L.t("linked.device"), parent.name, id: "parent")
            }
            if hasMore {
                TextButton(title: L.t(showAllFields ? "less.details" : "more.details"), id: "toggle-specifications") {
                    showAllFields.toggle()
                }
                if showAllFields {
                    ForEach(extra) { field in copyRow(field.title, item[field], id: field.rawValue) }
                    if let purchase = item.purchase { copyRow(L.t("purchase.date"), purchase.formatted, id: "purchase") }
                    if let installed = item.installed {
                        copyRow(L.t(item.kind == .paint ? "paint.date" : "installed.date"), installed.formatted, id: "installed")
                    }
                    ForEach(model.archive.media.filter { item.media.contains($0.id) }) { media in
                        MediaPreviewLink(media: media).padding(.horizontal, 12)
                    }
                    if !item.media.isEmpty {
                        TextButton(title: L.t("feature.attachments"), id: "export-item-attachments") {
                            model.feature(.attachments, panel: .attachments(item.id, false))
                        }
                    }
                }
            }
        }.card()
    }

    private func copyRow(_ key: String, _ value: String, id: String) -> some View {
        let icon = id == "warranty" ? "shield" : id == "size" ? "ruler" : "tag"
        let tint = id == "warranty" ? Palette.mustard : id == "size" ? Palette.green : Palette.blue
        return VStack(spacing: 0) {
            HStack {
                TintedIcon(name: icon, color: tint, size: 35)
                VStack(alignment: .leading, spacing: 4) {
                    Text(key).font(.caption).foregroundStyle(Palette.muted)
                    Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                }
                Spacer()
                Button {
                    UIPasteboard.general.string = value
                    model.notify(L.t("copied"))
                } label: {
                    Label(L.t("copy"), systemImage: "doc.on.doc")
                        .font(.caption2.bold()).padding(.horizontal, 7).frame(minWidth: 44, minHeight: 44)
                        .background(Palette.mist, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(Palette.forest).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(L.t("copy") + " " + key).accessibilityIdentifier("copy-" + id)
            }.padding(.horizontal, 12).padding(.vertical, 3)
            Divider().padding(.horizontal, 12)
        }
    }
}

struct PaintView: View {
    @EnvironmentObject private var model: HomeModel
    private var colors: [ArchiveItem] { model.items.filter { $0.kind == .paint && !$0.archived } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.t("paint")).font(.largeTitle.bold()).foregroundStyle(Palette.ink)
                    Text(L.t("paint.subtitle")).font(.subheadline).foregroundStyle(Palette.muted)
                }
                if colors.isEmpty { EmptyIllustration(title: L.t("paint.empty"), image: "emptyPaintBrush") }
                else {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle(title: L.t("swatches"), detail: L.f("swatches.count", colors.count))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 13) {
                            ForEach(colors) { item in
                                Button { model.go(.device(item.id)) } label: {
                                    VStack(spacing: 5) {
                                        Circle().fill(Color(rgb: item.color)).frame(width: 41, height: 41)
                                            .padding(3).overlay { Circle().strokeBorder(Palette.line, lineWidth: 1) }
                                        Text(item.name).font(.caption2.weight(.semibold)).lineLimit(2)
                                        Text(item[.code]).font(.caption2.monospaced()).foregroundStyle(Palette.muted)
                                    }.frame(width: 62).padding(2).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("swatch-" + item.id.uuidString)
                            }
                        }
                        }
                    }.padding(12).card()
                    SectionTitle(title: L.t("by.room"))
                    ForEach(model.rooms.map { Optional($0.id) } + [nil], id: \.self) { room in
                        ForEach(colors.filter { item in item.roomID == room || (room.map { (item.extraRoomIDs ?? []).contains($0) } ?? false) }) { item in
                            paintRow(item, room: room)
                        }
                    }
                }
                ForEach(model.items.filter { $0.kind == .paint && $0.archived }) { ItemRow(item: $0) }
            }.page()
        }
        .background(Palette.paper)
        .navigationTitle(L.t("house.archive")).navigationBarTitleDisplayMode(.inline)
        .homeBack(L.t("archive"))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ActionButton(title: L.t("add.paint"), icon: "plus", id: "add-paint", primary: false) { model.newItem(.paint) }
                .disabled(!model.canEdit)
                .padding(.horizontal, 20).padding(.vertical, 7)
                .background { Palette.paper.ignoresSafeArea(edges: .bottom) }
        }
    }

    private func paintRow(_ item: ArchiveItem, room: UUID?) -> some View {
        Button { model.go(.device(item.id)) } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12).fill(Color(rgb: item.color)).frame(width: 41, height: 41)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.archive.roomName(room)).font(.subheadline.bold())
                    Text([item[.location], item[.brand], item[.code], item[.sheen]].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Palette.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.green)
            }.frame(minHeight: 56).padding(10).contentShape(Rectangle())
        }.buttonStyle(.plain).card(radius: 16)
            .accessibilityIdentifier("paint-" + item.id.uuidString + "-" + (room?.uuidString ?? "none"))
    }
}


enum RoomStyle {
    private static let table: [([String], String, Color)] = [
        (["kitchen", "厨房", "廚房", "キッチン", "台所"], "fork.knife", Palette.clay),
        (["bath", "卫生间", "浴室", "衛浴", "洗面", "トイレ", "お風呂"], "shower", Palette.blue),
        (["bed", "卧室", "臥室", "寝室"], "bed.double", Palette.mustard),
        (["living", "客厅", "客廳", "リビング", "居間"], "sofa", Palette.green),
        (["study", "office", "书房", "書房", "書斎"], "books.vertical", Palette.brick),
        (["garage", "车库", "車庫", "ガレージ"], "car", Palette.muted),
        (["basement", "地下室", "地下"], "stairs", Palette.forest),
        (["entry", "hall", "玄关", "玄關", "玄関"], "door.left.hand.open", Palette.clay),
        (["laundry", "洗衣", "ランドリー"], "washer", Palette.blue),
        (["yard", "garden", "院", "花园", "花園", "庭"], "leaf", Palette.green)
    ]
    private static let cycle: [Color] = [Palette.clay, Palette.blue, Palette.mustard, Palette.green, Palette.brick]

    private static func match(_ name: String) -> (String, Color)? {
        let lower = name.lowercased()
        return table.first { $0.0.contains { lower.contains($0) } }.map { ($0.1, $0.2) }
    }

    static func icon(_ name: String) -> String { match(name)?.0 ?? "door.left.hand.closed" }

    static func color(_ name: String) -> Color {
        if let hit = match(name) { return hit.1 }
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return cycle[sum % cycle.count]
    }
}
