import PDFKit
import XCTest
@testable import HomeLog

extension CoreTests {
    func testRenovationBudgetTimelineAndExportsUseOneLedger() throws {
        let home = House(name: "Home")
        let other = House(name: "Other")
        let room = Room(homeID: home.id, name: "Kitchen")
        let foreignRoom = Room(homeID: other.id, name: "Hall")
        let start = day(2026, 12, 1)
        let finish = day(2026, 12, 8)
        let entry = LogEntry(homeID: home.id, roomID: room.id, kind: .expense, day: start,
                             title: "Countertop", amount: 150, currency: "USD")
        let euro = LogEntry(homeID: home.id, kind: .expense, day: start, title: "Tiles", amount: 50, currency: "EUR")
        let foreign = LogEntry(homeID: other.id, kind: .expense, day: start, title: "Paint", amount: 20, currency: "USD")
        let project = RenovationProject(homeID: home.id, roomID: room.id, name: "Kitchen upgrade", start: start,
                                        end: finish, currency: "USD", budget: 120)
        let task = RenovationTask(projectID: project.id, title: "Measure", due: start, done: start)
        let item = RenovationBudgetItem(projectID: project.id, category: "Materials", estimate: 165, entryID: entry.id)
        let marker = RenovationMilestone(projectID: project.id, title: "Install", planned: finish)
        let data = Archive(houses: [home, other], rooms: [room, foreignRoom], log: [entry, euro, foreign],
                           projects: [project], projectTasks: [task], projectBudget: [item], projectMilestones: [marker])
        try Backup.validate(data)
        let summary = RenovationSummary(project, archive: data)
        XCTAssertEqual(summary.progress, 1)
        XCTAssertEqual(summary.estimated, 165)
        XCTAssertEqual(summary.spent, 150)
        XCTAssertEqual(summary.remaining, -30)
        XCTAssertEqual(summary.timeline.map(\.title), ["Measure", "Install"])
        XCTAssertEqual(summary.timeline.first?.actual, start)
        XCTAssertTrue(summary.timeline[1].overdue(on: finish.adding(.day, 1)))
        let grouped = SpendingRow.summarize(data.log, houses: data.houses, projectArchive: data)
        let regular = SpendingRow.summarize(data.log, houses: data.houses)
        XCTAssertEqual(grouped.filter { $0.project == project.name }.map(\.amount), [150])
        for code in ["USD", "EUR"] {
            XCTAssertEqual(grouped.filter { $0.currency == code }.map(\.amount).reduce(0, +),
                           regular.filter { $0.currency == code }.map(\.amount).reduce(0, +))
        }
        XCTAssertTrue(SpendingRow.csv(grouped, year: 2026, includeProjects: true).contains(project.name))
        XCTAssertFalse(SpendingRow.csv(regular, year: 2026).contains(project.name))
        let plain = PDFContent(archive: data, house: home, options: PDFOptions(), today: start)
        let detailed = PDFContent(archive: data, house: home, options: PDFOptions(projects: true), today: start)
        XCTAssertFalse(plain.lines.contains { $0.text.contains(project.name) })
        XCTAssertTrue(detailed.lines.contains { $0.text.contains(project.name) })
        XCTAssertTrue(detailed.lines.contains { $0.text.contains(L.t("project.variance")) })

        var invalid = data
        invalid.projectBudget.append(RenovationBudgetItem(projectID: project.id, category: "Duplicate", entryID: entry.id))
        XCTAssertThrowsError(try Backup.validate(invalid))
        for mismatch in [euro, foreign] {
            invalid = data
            invalid.projectBudget[0].entryID = mismatch.id
            XCTAssertThrowsError(try Backup.validate(invalid))
        }
        invalid = data
        invalid.projects[0].roomID = foreignRoom.id
        XCTAssertThrowsError(try Backup.validate(invalid))
        invalid = data
        invalid.projects[0].end = start.adding(.day, -1)
        XCTAssertThrowsError(try Backup.validate(invalid))
        invalid = data
        invalid.projects[0].status = .completed
        XCTAssertThrowsError(try Backup.validate(invalid))
        invalid = data
        invalid.removeProject(project.id)
        try Backup.validate(invalid)
        XCTAssertEqual(invalid.log, data.log)
        XCTAssertTrue(invalid.projectTasks.isEmpty && invalid.projectBudget.isEmpty && invalid.projectMilestones.isEmpty)
    }

    func testOldFilesAndBackupCopiesKeepAttachmentsAndValidReferences() throws {
        let home = House(name: "Home")
        let second = House(name: "Cabin")
        let attachment = Media(name: "Invoice.txt", bytes: Data("sandbox sample".utf8))
        let entry = LogEntry(homeID: home.id, kind: .expense, title: "Invoice", amount: 100, currency: "USD",
                             media: [attachment.id])
        let project = RenovationProject(homeID: home.id, name: "Kitchen", currency: "USD")
        let budget = RenovationBudgetItem(projectID: project.id, category: "Invoice", entryID: entry.id)
        let data = Archive(houses: [home, second], log: [entry], media: [attachment], projects: [project],
                           projectBudget: [budget])
        let encoded = try Backup.encode(data, selectedHome: second.id)
        let restored = try Backup.decodeWithSelection(encoded)
        XCTAssertEqual(restored.archive, data)
        XCTAssertEqual(restored.selectedHome, second.id)
        let detached = restored.archive.detachedCopy(selectedHome: restored.selectedHome)
        try Backup.validate(detached.archive)
        XCTAssertEqual(detached.selectedHome, detached.archive.houses[1].id)
        XCTAssertNotEqual(detached.archive.houses[0].id, home.id)
        XCTAssertNotEqual(detached.archive.log[0].id, entry.id)
        XCTAssertEqual(detached.archive.projectBudget[0].entryID, detached.archive.log[0].id)
        XCTAssertEqual(detached.archive.projectBudget[0].projectID, detached.archive.projects[0].id)
        XCTAssertEqual(detached.archive.log[0].media, [detached.archive.media[0].id])
        XCTAssertEqual(detached.archive.media[0].bytes, attachment.bytes)

        var legacy = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var archive = try XCTUnwrap(legacy["archive"] as? [String: Any])
        for key in ["projects", "projectTasks", "projectBudget", "projectMilestones"] { archive[key] = nil }
        legacy["archive"] = archive
        legacy["version"] = 1
        legacy["selectedHome"] = nil
        let decoded = try Backup.decode(JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(decoded.houses, data.houses)
        XCTAssertEqual(decoded.media, [attachment])
        XCTAssertTrue(decoded.projects.isEmpty)
        let oldState: [String: Any] = ["archive": archive, "selectedHome": second.id.uuidString,
                                        "firstPaywallShown": true, "notifications": false, "sampled": []]
        let file = try JSONDecoder().decode(AppData.self, from: JSONSerialization.data(withJSONObject: oldState))
        XCTAssertEqual(file.selectedHome, second.id)
        XCTAssertEqual(file.archive, decoded)
        XCTAssertNil(file.shares)
    }

    @MainActor
    func testProjectQuotaOwnerAndInvitedRoles() throws {
        let home = House(name: "Home")
        let guestHome = House(name: "Invited")
        let project = RenovationProject(homeID: home.id, name: "Kitchen", currency: "USD")
        let guestProject = RenovationProject(homeID: guestHome.id, name: "Porch", currency: "USD")
        let task = RenovationTask(projectID: guestProject.id, title: "Measure")
        let data = Archive(houses: [home, guestHome], projects: [guestProject], projectTasks: [task])
        let binding = ShareBinding(homeID: guestHome.id, owner: "owner", account: "guest", role: .editor, published: true)
        var state = AppData(archive: data, selectedHome: home.id, shares: [guestHome.id: binding])
        let model = HomeModel(initialState: state)
        XCTAssertEqual(model.state.ownHomeCount, 1)
        XCTAssertTrue(model.canAddProject)
        try model.saveProject(project)
        guard !Launch.freePeriod else { return }
        XCTAssertFalse(model.canAddProject)
        let other = RenovationProject(homeID: home.id, name: "Bath", currency: "USD")
        XCTAssertThrowsError(try model.saveProject(other)) { XCTAssertEqual($0 as? HomeError, .premium) }
        var archived = project
        archived.status = .archived
        try model.saveProject(archived)
        try model.saveProject(other)
        XCTAssertThrowsError(try model.saveProject(project))
        try model.select(guestHome.id)
        XCTAssertFalse(model.ownsHouse)
        XCTAssertThrowsError(try model.saveProject(guestProject))
        try model.toggleProjectTask(task)
        XCTAssertNotNil(model.archive.projectTasks[0].done)
        XCTAssertEqual(model.state.shares?[guestHome.id]?.pending.count, 1)
        var budget = RenovationBudgetItem(projectID: guestProject.id, category: "Materials")
        let paid = LogEntry(homeID: guestHome.id, kind: .expense, title: "Paint", amount: 30, currency: "USD")
        try model.record(paid, newMedia: [], budget: budget)
        budget.entryID = paid.id
        XCTAssertEqual(model.archive.projectBudget, [budget])
        XCTAssertEqual(model.archive.project(for: paid.id)?.id, guestProject.id)
        XCTAssertEqual(model.state.shares?[guestHome.id]?.pending.last?.edits.count, 2)
        state.selectedHome = guestHome.id
        state.shares?[guestHome.id]?.role = .viewer
        let viewer = HomeModel(initialState: state)
        XCTAssertFalse(viewer.canEdit)
        XCTAssertThrowsError(try viewer.toggleProjectTask(task))
        XCTAssertThrowsError(try viewer.record(paid, newMedia: []))
        XCTAssertThrowsError(try viewer.saveRoom(Room(homeID: guestHome.id, name: "Can't save")))
        viewer.setSharedReminders(true)
        XCTAssertTrue(viewer.state.sharedReminders?.contains(guestHome.id) == true)
        XCTAssertTrue(viewer.state.shares?[guestHome.id]?.pending.isEmpty == true)

        state.selectedHome = home.id
        let pro = HomeModel(initialState: state, purchases: Purchases(entitlement: Entitlement(purchasedPro: true)))
        try pro.saveProject(project)
        try pro.saveProject(other)
        XCTAssertEqual(pro.projects.count, 2)
    }

    func testCloudScopeSanitizesHouseAndReminderStateAndPersistsOutbox() throws {
        let due = day(2026, 12, 1)
        let home = House(name: "Home", address: "24 Private Way", owner: "Owner Name", contact: "private@example.com")
        let other = House(name: "Secret second home")
        let file = Media(name: "receipt.txt", bytes: Data("some bytes".utf8))
        let task = CareTask(homeID: home.id, title: "Service", due: due, snoozeUntil: due.date, reminders: false, leadDays: [1, 3])
        let room = Room(homeID: home.id, name: "Utility")
        let entry = LogEntry(homeID: home.id, roomID: room.id, title: "Shared entry", media: [file.id])
        var archive = Archive(houses: [home, other], rooms: [room], tasks: [task], log: [entry], media: [file])
        let snapshot = archive.shareSnapshot(home.id)
        let bytes = try JSONEncoder().encode(snapshot)
        let code = String(decoding: bytes, as: UTF8.self)
        for secret in [home.address, home.owner, home.contact, other.name] { XCTAssertFalse(code.contains(secret)) }
        let fragment = try Archive.sharedFragment(snapshot, homeID: home.id)
        XCTAssertEqual(fragment.houses.map(\.id), [home.id])
        XCTAssertEqual(fragment.media, [file])
        XCTAssertTrue(fragment.tasks[0].reminders)
        XCTAssertTrue(fragment.tasks[0].leadDays.isEmpty)
        XCTAssertNil(fragment.tasks[0].snoozeUntil)
        XCTAssertThrowsError(try Archive.sharedFragment(snapshot, homeID: other.id))
        try archive.replaceSharedHome(home.id, with: snapshot)
        XCTAssertEqual(archive.houses, [home, other])
        XCTAssertEqual(archive.tasks, [task])

        var modified = snapshot
        modified[ShareValue.log(entry).key] = nil
        modified[ShareValue.media(file).key] = nil
        let batch = ShareBatch.difference(snapshot, modified)
        XCTAssertTrue(batch.edits.allSatisfy { $0.after == nil })
        var binding = ShareBinding(homeID: home.id, owner: "owner", account: "owner", role: .owner, published: true)
        binding.server = snapshot.mapValues { ShareServerRecord(value: $0, fields: Data([0]), changeTag: "v1") }
        binding.pending = [batch]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalStore(directory: directory)
        try archive.replaceSharedHome(home.id, with: modified)
        try store.save(AppData(archive: archive, selectedHome: home.id, shares: [home.id: binding]))
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.archive, archive)
        XCTAssertEqual(loaded.shares?[home.id], binding)
    }

    func testCloudRebaseConflictsArePerRecordAndCompletionIsIdempotent() throws {
        let date = day(2026, 12, 1)
        let home = House(name: "Home")
        let a = Room(homeID: home.id, name: "Kitchen")
        let b = Room(homeID: home.id, name: "Bath")
        let task = CareTask(homeID: home.id, title: "Service", due: date)
        let initial = Archive(houses: [home], rooms: [a, b], tasks: [task])
        var first = initial
        var second = initial
        let firstChange = try first.complete(task.id, occurrence: date, on: date, today: date)
        let secondChange = try second.complete(task.id, occurrence: date, on: date.adding(.day, 1), today: date.adding(.day, 1))
        XCTAssertEqual(firstChange.entry?.id, secondChange.entry?.id)
        XCTAssertNotEqual(CompletionID.make(home: home.id, task: task.id, occurrence: date),
                          CompletionID.make(home: home.id, task: task.id, occurrence: date.adding(.day, 1)))
        second.rooms[0].name = "Server kitchen"
        let base = initial.shareSnapshot(home.id)
        let remote = second.shareSnapshot(home.id)
        var localA = initial
        var localB = initial
        localA.rooms[0].name = "Draft kitchen"
        localB.rooms[1].name = "Draft bath"
        let draftA = ShareBatch.difference(base, localA.shareSnapshot(home.id))
        let draftB = ShareBatch.difference(base, localB.shareSnapshot(home.id))
        let completion = ShareBatch.difference(base, first.shareSnapshot(home.id), completionID: firstChange.entry?.id)
        XCTAssertEqual(completion.edits.count, 2)
        var binding = ShareBinding(homeID: home.id, owner: "owner", account: "guest", role: .editor, published: true)
        binding.server = remote.mapValues { ShareServerRecord(value: $0, fields: Data(), changeTag: "v2") }
        binding.pending = [draftA, draftB, completion]
        let rebased = try binding.reconcile()
        XCTAssertEqual(binding.pending, [draftB])
        XCTAssertEqual(binding.conflicts, [draftA])
        let house = try Archive.sharedFragment(rebased, homeID: home.id)
        XCTAssertEqual(house.rooms.first { $0.id == a.id }?.name, "Server kitchen")
        XCTAssertEqual(house.rooms.first { $0.id == b.id }?.name, "Draft bath")
        XCTAssertEqual(house.log, second.log)
        let stale = ShareEditBaseline(homeID: home.id, keys: [ShareValue.room(a).key], values: base)
        let adjusted = ShareBatch.difference(remote, localA.shareSnapshot(home.id))
        XCTAssertNotNil(stale.conflictingDraft(adjusted))
        var unchangedEditor = remote
        unchangedEditor[ShareValue.room(a).key] = .room(a)
        let unchangedAttempt = ShareBatch.difference(remote, unchangedEditor)
        XCTAssertEqual(stale.conflictingDraft(unchangedAttempt)?.edits.count, 0)
        binding.role = .viewer
        XCTAssertEqual(try binding.reconcile(), remote)
        XCTAssertTrue(binding.pending.isEmpty)
        XCTAssertEqual(binding.conflicts, [draftA, draftB])
    }

    @MainActor
    func testCloudTokenExpiryAndAttachmentFailurePreserveLastCommitAndPending() async throws {
        let home = House(name: "Home")
        let base = Archive(houses: [home]).shareSnapshot(home.id)
        let records = base.mapValues { ShareServerRecord(value: $0, fields: Data(), changeTag: "v1") }
        let stale = ShareServerRecord(value: nil, fields: Data(), changeTag: "stale")
        var binding = ShareBinding(homeID: home.id, owner: "owner", account: "guest", role: .editor, published: true)
        binding.server = records.merging(["stale": stale]) { current, _ in current }
        let added = Room(homeID: home.id, name: "Draft")
        var after = base
        after[ShareValue.room(added).key] = .room(added)
        binding.pending = [ShareBatch.difference(base, after)]
        let saved = binding
        var attempts: [String?] = []
        do {
            _ = try await ShareZoneRead.pull(from: binding.server, token: "expired") { token in
                attempts.append(token)
                if token == "expired" { throw ShareZoneRead.ExpiredToken() }
                if token == "next" { throw HomeError.missing }
                return ShareZoneRead.Page(records: records, deletions: [], token: "next", more: true)
            }
            XCTFail("A failed attachment page must fail the pull")
        } catch {
            XCTAssertEqual(error as? HomeError, .missing)
        }
        XCTAssertEqual(attempts, ["expired", nil, "next"])
        XCTAssertEqual(binding, saved)

        let rebuilt = try await ShareZoneRead.pull(from: binding.server, token: "expired") { token in
            if token != nil { throw ShareZoneRead.ExpiredToken() }
            return ShareZoneRead.Page(records: records, deletions: [], token: "new-token", more: false)
        }
        XCTAssertEqual(rebuilt.token, "new-token")
        binding.server = rebuilt.records
        XCTAssertEqual(try binding.reconcile(), after)
        XCTAssertEqual(binding.pending, saved.pending)
        let journal = binding.pending
        _ = try binding.reconcile()
        XCTAssertEqual(binding.pending, journal)
        binding.server = after.mapValues { ShareServerRecord(value: $0, fields: Data(), changeTag: "v2") }
        XCTAssertEqual(try binding.reconcile(), after)
        XCTAssertTrue(binding.pending.isEmpty)
    }
}

final class CoreTests: XCTestCase {
    private func day(_ y: Int, _ m: Int, _ d: Int) -> CivilDay { CivilDay(year: y, month: m, day: d)! }

    func testCycleClampsMonthEndAndCrossesYears() {
        XCTAssertEqual(Cycle().next(after: day(2026, 1, 31)), day(2026, 2, 28))
        XCTAssertEqual(Cycle().next(after: day(2028, 1, 31)), day(2028, 2, 29))
        XCTAssertEqual(Cycle().next(after: day(2026, 12, 31)), day(2027, 1, 31))
        XCTAssertEqual(Cycle(unit: .year).next(after: day(2028, 2, 29)), day(2029, 2, 28))
        XCTAssertEqual(Cycle(unit: .week, count: 2).next(after: day(2026, 12, 27)), day(2027, 1, 10))
        XCTAssertEqual(Cycle(unit: .day).next(after: day(2026, 12, 31)), day(2027, 1, 1))
    }

    func testSeasonIsAnchoredAndCrossesYear() {
        let cycle = Cycle(unit: .season, months: [10, 4])
        XCTAssertEqual(cycle.next(after: day(2026, 4, 1)), day(2026, 10, 1))
        XCTAssertEqual(cycle.next(after: day(2026, 12, 31)), day(2027, 4, 1))
        XCTAssertEqual(cycle.next(after: day(2026, 9, 30)), day(2026, 10, 1))
        XCTAssertFalse(Cycle(unit: .season, months: [0, 13]).valid)
        XCTAssertFalse(Cycle(unit: .season, months: [10, 10]).valid)
    }

    func testCompleteThenUndoRestoresTaskAndHistory() throws {
        let today = day(2026, 11, 29)
        var archive = Seed.archive(today: today)
        let task = try XCTUnwrap(archive.tasks.first)
        let original = archive
        let action = try archive.complete(task.id, occurrence: task.due, on: today, today: today)
        XCTAssertEqual(archive.tasks[0].due, day(2026, 12, 29))
        XCTAssertEqual(archive.log.last?.taskID, task.id)
        XCTAssertEqual(archive.log.last?.deviceID, task.deviceID)
        XCTAssertThrowsError(try archive.complete(task.id, occurrence: task.due, on: today, today: today))
        try archive.undo(action)
        XCTAssertEqual(archive.tasks, original.tasks)
        XCTAssertEqual(archive.log, original.log)
        XCTAssertThrowsError(try archive.undo(action))
    }

    func testEarlySeasonalCompleteAndSkipRetainScheduleAnchor() throws {
        let home = House(name: "Home")
        let task = CareTask(homeID: home.id, title: "Gutter", cycle: Cycle(unit: .season, months: [4, 10]), due: day(2027, 4, 1))
        var archive = Archive(houses: [home], tasks: [task])
        let early = try archive.complete(task.id, occurrence: task.due, on: day(2027, 3, 30), today: day(2027, 3, 31))
        XCTAssertEqual(archive.tasks[0].due, day(2027, 10, 1))
        try archive.undo(early)
        let skipped = try archive.skip(task.id, occurrence: task.due, today: day(2027, 4, 1))
        XCTAssertEqual(archive.tasks[0].lastSkipped, day(2027, 4, 1))
        XCTAssertTrue(archive.log.isEmpty)
        try archive.undo(skipped)
        XCTAssertEqual(archive.tasks, [task])
    }

    func testCodeWhitelistVersionBoundsAndDuplicateSkipping() throws {
        let template = TaskTemplate(title: "Clean AC", cycle: Cycle(unit: .week, count: 2), note: "Private note")
        let text = try ChecklistCode.encode([template])
        XCTAssertTrue(text.hasPrefix("HL1:"))
        let decoded = try ChecklistCode.decode(text)
        XCTAssertEqual(decoded.first?.title, template.title)
        XCTAssertEqual(decoded.first?.cycle, template.cycle)
        XCTAssertEqual(decoded.first?.note, "")
        let home = House(name: "Home")
        var archive = Archive(houses: [home])
        let additions = try TaskTemplate.additions(decoded + decoded, archive: archive, homeID: home.id, start: day(2026, 11, 29))
        XCTAssertEqual(additions.count, 1)
        archive.tasks = additions
        XCTAssertTrue(try TaskTemplate.additions(decoded, archive: archive, homeID: home.id, start: day(2026, 11, 29)).isEmpty)

        func code(_ json: String) -> String { "HL1:" + Data(json.utf8).base64EncodedString() }
        let invalid = [
            "HL1:bad!", "HL2:AAAA", String(repeating: "A", count: ChecklistCode.maxLength + 1),
            code(#"{"version":2,"tasks":[{"title":"AC","cycle":{"unit":"week","count":1,"months":[]}}]}"#),
            code(#"{"version":1,"tasks":[{"title":"AC","cycle":{"unit":"week","count":1,"months":[],"address":"x"}}]}"#),
            code(#"{"version":1,"tasks":[{"title":"AC","cycle":{"unit":"week","count":999,"months":[]}}]}"#),
            code(#"{"version":1,"tasks":[{"title":"AC","serial":"x","cycle":{"unit":"week","count":1,"months":[]}}]}"#),
            code(#"{"version":1,"tasks":[{"title":"AC","cycle":{"unit":"season","count":1,"months":[13]}}]}"#),
            code(#"{"version":1,"tasks":[],"address":"x"}"#)
        ]
        for input in invalid { XCTAssertThrowsError(try ChecklistCode.decode(input)) }
    }

    func testFreeLimitsAllowEditsAndProAllowsAdds() {
        let free = Entitlement()
        let pro = Entitlement(purchasedPro: true)
        XCTAssertFalse(Launch.freePeriod)
        for (limit, expected) in [(Entitlement.freeHomes, 1), (Entitlement.freeItems, 12), (Entitlement.freeTasks, 6)] {
            XCTAssertEqual(limit, expected)
            XCTAssertTrue(free.allowsAdding(to: limit - 1, limit: limit))
            XCTAssertFalse(free.allowsAdding(to: limit, limit: limit))
            XCTAssertFalse(free.allowsAdding(2, to: limit - 1, limit: limit))
            XCTAssertTrue(free.allowsAdding(0, to: limit + 4, limit: limit))
            XCTAssertTrue(pro.allowsAdding(to: limit + 4, limit: limit))
        }
    }

    func testSamplesConsumeOnlyAfterSuccessfulConfirmedResultAndRemainIndependent() throws {
        let free = Entitlement()
        var used = Set<PremiumFeature>()
        XCTAssertThrowsError(try free.generate(.pdf, used: &used, confirmed: false) { 42 })
        XCTAssertThrowsError(try free.generate(.pdf, used: &used, confirmed: true) { () throws -> Int in
            throw HomeError.invalid
        })
        XCTAssertTrue(used.isEmpty)
        for feature in PremiumFeature.allCases {
            XCTAssertEqual(free.access(feature, used: used), .sample)
            XCTAssertEqual(try free.generate(feature, used: &used, confirmed: true) { 42 }, 42)
            XCTAssertEqual(free.access(feature, used: used), .locked)
            XCTAssertThrowsError(try free.generate(feature, used: &used, confirmed: true) { 43 })
        }
        var proUsage = Set<PremiumFeature>()
        XCTAssertEqual(try Entitlement(purchasedPro: true).generate(.pdf, used: &proUsage, confirmed: false) { 42 }, 42)
        XCTAssertTrue(proUsage.isEmpty)
    }

    @MainActor
    func testPDFHidesAddressAndSerialByDefaultAndRendersWithOptIn() throws {
        let today = day(2026, 11, 29)
        var data = Seed.archive(today: today)
        let home = try XCTUnwrap(data.houses.first)
        let serial = data.items[0][.serial]
        data.log[0].title += " " + home.address
        let content = PDFContent(archive: data, house: home, options: PDFOptions(paper: .letter), today: today)
        let bytes = try Documents.pdf(content, paper: .letter)
        let text = try XCTUnwrap(PDFDocument(data: bytes)?.string)
        XCTAssertFalse(text.contains(home.address))
        XCTAssertFalse(text.contains(serial))
        XCTAssertFalse(text.contains(home.contact))
        XCTAssertTrue(text.contains("AHU-1625"))
        XCTAssertEqual(PDFDocument(data: bytes)?.page(at: 0)?.bounds(for: .mediaBox).width, 612)
        var options = PDFOptions(paper: .a4)
        options.address = true
        options.serial = true
        let withPrivacy = PDFContent(archive: data, house: home, options: options, today: today)
        let rendered = try Documents.pdf(withPrivacy, paper: .a4)
        let withText = try XCTUnwrap(PDFDocument(data: rendered)?.string)
        XCTAssertTrue(withText.contains(home.address))
        XCTAssertTrue(withText.contains(serial))
        XCTAssertEqual(PDFDocument(data: rendered)?.page(at: 0)?.bounds(for: .mediaBox).width, 595)
    }

    func testBackupRoundTripWithAttachmentsAndRejectsInvalidReferences() throws {
        var archive = Seed.archive()
        let file = Media(name: "manual.txt", bytes: Data("Equipment manual".utf8))
        archive.media = [file]
        archive.items[0].media = [file.id]
        let data = try Backup.encode(archive)
        XCTAssertEqual(try Backup.decode(data), archive)
        XCTAssertEqual(try Backup.decode(data).media.first?.bytes, file.bytes)
        let payload = try XCTUnwrap(String(data: data, encoding: .utf8))
        let tampered = payload.replacingOccurrences(of: file.bytes.base64EncodedString(),
                                                    with: Data("Other content".utf8).base64EncodedString())
        XCTAssertNotEqual(tampered, payload)
        XCTAssertThrowsError(try Backup.decode(Data(tampered.utf8)))
        archive.media = []
        XCTAssertThrowsError(try Backup.encode(archive))
        archive.version = 9
        XCTAssertThrowsError(try Backup.encode(archive))
    }

    func testMilestoneRequiresFullYearWithFourSeasons() {
        let home = House(name: "Home")
        let first = day(2025, 11, 29)
        var archive = Archive(houses: [home])
        archive.log = [0, 3, 6, 9, 12].map {
            LogEntry(homeID: home.id, kind: .maintenance, day: first.adding(.month, $0), title: "Care")
        }
        XCTAssertFalse(archive.reachedYear(through: day(2026, 11, 28)))
        XCTAssertTrue(archive.reachedYear(through: day(2026, 11, 29)))
        XCTAssertEqual(DownloadCode.url(storeID: "123456789").absoluteString, "https://apps.apple.com/app/id123456789")
    }

    func testProContactLinksAndOldEntriesDecode() throws {
        XCTAssertEqual(LogView.contactURL("+1 (555) 010-0200")?.absoluteString, "tel:+15550100200")
        XCTAssertEqual(LogView.contactURL("pro@example.com")?.absoluteString, "mailto:pro@example.com")
        XCTAssertNil(LogView.contactURL("ok"))
        var entry = LogEntry(homeID: UUID())
        entry.vendor = "Cedar Plumbing"
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        object["vendorContact"] = nil
        let old = try JSONDecoder().decode(LogEntry.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.vendorContact)
        XCTAssertEqual(old.vendor, "Cedar Plumbing")
    }
}
