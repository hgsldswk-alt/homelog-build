import Foundation
import UIKit

enum Seed {
    static func applyRenovation(to archive: inout Archive, today: CivilDay) {
        guard let home = archive.houses.first else { return }
        let room = archive.rooms.first { $0.homeID == home.id }?.id
        let project = RenovationProject(homeID: home.id, roomID: room, name: L.t("seed.project.name"),
                                        start: today.adding(.day, -10), end: today.adding(.day, 25),
                                        currency: "USD", budget: 800)
        let entry = LogEntry(homeID: home.id, roomID: room, kind: .expense, day: today,
                             title: L.t("seed.project.cost"), amount: 950, currency: "USD")
        archive.projects.append(project)
        archive.projectTasks += [
            RenovationTask(projectID: project.id, title: L.t("seed.project.measured"),
                           due: today.adding(.day, -8), done: today.adding(.day, -9)),
            RenovationTask(projectID: project.id, title: L.t("seed.project.task"), order: 1,
                           due: today.adding(.day, 8))
        ]
        archive.log.append(entry)
        archive.projectBudget.append(RenovationBudgetItem(projectID: project.id, category: L.t("seed.project.cost"),
                                                         estimate: 725, entryID: entry.id))
        archive.projectMilestones.append(RenovationMilestone(projectID: project.id,
                                                            title: L.t("seed.project.milestone"),
                                                            planned: today.adding(.day, -2)))
    }

    static func archive(today: CivilDay = CivilDay()) -> Archive {
        let home = House(name: L.t("my.home"), address: "24 Cedar Lane", owner: "Alex", contact: "owner@example.com")
        let basement = Room(homeID: home.id, name: L.t("seed.basement"))
        let living = Room(homeID: home.id, name: L.t("seed.living"))
        let study = Room(homeID: home.id, name: L.t("seed.study"))
        let hall = Room(homeID: home.id, name: L.t("seed.hall"))
        let kitchen = Room(homeID: home.id, name: L.t("seed.kitchen"))
        var ac = ArchiveItem(homeID: home.id, roomID: basement.id, kind: .appliance, name: L.t("seed.ac"))
        ac.fields = [.location: L.t("seed.hvacRoom"), .brand: "Cedar Air", .model: "AHU-1625",
                     .serial: "SN-493021", .size: "16 × 25 × 1 " + L.t("seed.inches")]
        ac.warranty = today.adding(.year, 2)
        let nameplate = NSDataAsset(name: "SampleNameplate").map {
            Media(name: L.t("nameplate") + ".jpg", bytes: $0.data)
        }
        if let nameplate { ac.media = [nameplate.id] }
        var filter = ArchiveItem(homeID: home.id, roomID: basement.id, deviceID: ac.id, kind: .filter, name: L.t("seed.filter"))
        filter.fields = [.size: ac[.size], .measurement: L.t("seed.nominal"), .merv: "8"]
        var bulb = ArchiveItem(homeID: home.id, roomID: kitchen.id, kind: .bulb, name: L.t("seed.bulb"))
        bulb.fields = [.base: "E26", .kelvin: "2700 K", .lumens: "800 lm"]
        let paints: [(Room, String, String, String, String, UInt32)] = [
            (living, "marble", "wall", "WM-08", "eggshell", 0xEEE7D7),
            (study, "sage", "accent", "SG-14", "matte", 0xAEBDA1),
            (hall, "terra", "half", "TC-26", "satin", 0xD9A18C),
            (kitchen, "harbor", "cabinet", "MB-12", "semi", 0x9EB0C1)
        ]
        var items = [ac, filter, bulb]
        for (room, key, surface, code, sheen, color) in paints {
            var paint = ArchiveItem(homeID: home.id, roomID: room.id, kind: .paint, name: L.t("seed." + key))
            paint.color = color
            paint.fields = [.location: L.t("seed." + surface), .brand: "Cedar & Co.",
                            .code: code, .sheen: L.t("seed." + sheen)]
            items.append(paint)
        }
        let hvac = CareTask(homeID: home.id, roomID: basement.id, deviceID: ac.id,
                            title: L.t("template.hvac"), due: today.adding(.day, 3))
        let smoke = CareTask(homeID: home.id, roomID: hall.id, title: L.t("template.smoke"),
                             due: today.adding(.day, 9))
        let gutters = CareTask(homeID: home.id, title: L.t("template.gutters"),
                               cycle: Cycle(unit: .season, months: [4, 10]), due: today.adding(.month, 3),
                               lastDone: today.adding(.day, -4))
        var logs: [LogEntry] = [
            LogEntry(homeID: home.id, roomID: basement.id, deviceID: ac.id, day: today.adding(.day, -33),
                     title: L.t("seed.pipe"), vendor: "Cedar Plumbing", amount: 85, currency: "USD"),
            LogEntry(homeID: home.id, roomID: basement.id, deviceID: ac.id, taskID: hvac.id, kind: .maintenance,
                     day: today.adding(.month, -3), title: hvac.title, amount: 18, currency: "USD"),
            LogEntry(homeID: home.id, kind: .expense, day: today.adding(.day, -11),
                     title: L.t("seed.supplies"), amount: 32, currency: "USD"),
            LogEntry(homeID: home.id, taskID: gutters.id, kind: .maintenance,
                     day: today.adding(.day, -4), title: gutters.title)
        ]
        for month in 0..<8 {
            let date = today.adding(.month, -month)
            let anchor = CivilDay(year: date.year, month: date.month, day: 1) ?? date
            if !logs.contains(where: { $0.kind == .maintenance && $0.day.month == date.month && $0.day.year == date.year }) {
                logs.append(LogEntry(homeID: home.id, taskID: gutters.id, kind: .maintenance, day: anchor, title: gutters.title))
            }
        }
        return Archive(houses: [home], rooms: [basement, living, study, hall, kitchen],
                       items: items, tasks: [hvac, smoke, gutters], log: logs, media: nameplate.map { [$0] } ?? [])
    }

    static func applyHomeState(to archive: inout Archive, arguments: [String], today: CivilDay) {
        if arguments.contains("-state-empty") {
            archive.tasks.removeAll()
            return
        }
        guard let first = archive.tasks.indices.first else { return }

        if arguments.contains("-state-today") { archive.tasks[first].due = today }
        if arguments.contains("-state-overdue") { archive.tasks[first].due = today.adding(.day, -5) }
        if arguments.contains("-state-unknown") {
            archive.tasks[first].title = L.t("seed.porch.swing")
            archive.tasks[first].art = nil
        }
        if arguments.contains("-state-done") {
            let monthStart = today.adding(.day, 1 - today.day)
            let nextMonth = monthStart.adding(.month, 1)
            let pending = archive.tasks.indices.filter { (monthStart..<nextMonth).contains(archive.tasks[$0].due) }
            for index in pending.isEmpty ? [first] : pending {
                let task = archive.tasks[index]
                archive.tasks[index].lastDone = today
                if task.due < nextMonth { archive.tasks[index].due = task.due.adding(.month, 1) }
                archive.log.append(LogEntry(homeID: task.homeID, roomID: task.roomID, deviceID: task.deviceID,
                                            taskID: task.id, kind: .maintenance, day: today, title: task.title))
            }
        }
    }
}
