import XCTest
@testable import HomeLog

final class CareToolsTests: XCTestCase {
    func testWarrantyRemindsSevenDaysBeforeAndOnTheDateOnlyForActiveItems() throws {
        let home = UUID()
        let today = date(2026, 12, 3)
        let due = today.adding(.day, 7)
        let item = ArchiveItem(homeID: home, kind: .appliance, name: "Heater", warranty: due)
        var archived = ArchiveItem(homeID: home, kind: .appliance, name: "Old heater", warranty: today)
        archived.archived = true
        let expired = ArchiveItem(homeID: home, kind: .appliance, name: "Old fan", warranty: today.adding(.day, -1))
        let far = ArchiveItem(homeID: home, kind: .appliance, name: "New fan", warranty: today.adding(.day, 31))
        let deadlines = WarrantyDeadline.upcoming(in: [archived, expired, far, item], from: today)
        XCTAssertEqual(deadlines.map(\.id), [item.id])
        XCTAssertEqual(try XCTUnwrap(deadlines.first).reminderDays, [today, due])
        XCTAssertEqual(WarrantyDeadline.upcoming(in: [item], from: due).map(\.id), [item.id])
        XCTAssertTrue(WarrantyDeadline.upcoming(in: [item], from: due.adding(.day, 1)).isEmpty)
    }

    func testRecommendationsAdaptToHomeEquipmentSeasonHistoryAndFocus() throws {
        var home = House(name: "Home", building: .detached)
        let other = House(name: "Other", building: .apartment)
        let today = date(2026, 12, 3)
        let filter = ArchiveItem(homeID: home.id, kind: .filter, name: "Air filter")
        let outsider = ArchiveItem(homeID: other.id, kind: .filter, name: "Other filter")
        let leaks = [LogEntry(homeID: home.id, day: today, title: "Pipe leak"),
                     LogEntry(homeID: home.id, day: today.adding(.day, -3), title: "Faucet leak")]
        var archive = Archive(houses: [home, other], items: [filter, outsider], log: leaks)
        let japan = CareSuggestion.recommendations(house: home, archive: archive, today: today, region: .japan, focus: nil)
        XCTAssertEqual(japan.compactMap { $0.device?.id }, [filter.id])
        XCTAssertEqual(japan.first { $0.key == "suggest.gutter" }?.day, date(2027, 5, 1))
        XCTAssertTrue(japan.contains { $0.key == "suggest.plumbing" && $0.action == .project })
        archive.tasks = [CareTask(homeID: home.id, deviceID: filter.id, title: "Already scheduled")]
        home.building = .apartment
        let apartment = CareSuggestion.recommendations(house: home, archive: archive, today: today, region: .northAmerica, focus: nil)
        XCTAssertFalse(apartment.contains { $0.key == "suggest.gutter" || $0.device != nil })
        XCTAssertTrue(apartment.contains { $0.key == "suggest.draft" })
        let climate = CareSuggestion.recommendations(house: home, archive: archive, today: today, region: .northAmerica, focus: .climate)
        XCTAssertEqual(climate.map(\.key), ["suggest.vent"])
        XCTAssertEqual(climate.first?.day, date(2027, 4, 1))
    }

    func testFaultAdviceUsesTextPhotoAndEquipmentAndPrioritizesHazards() {
        XCTAssertEqual(FaultAdvice.resolve(text: "水漏れが止まりません"), .plumbing)
        XCTAssertEqual(FaultAdvice.resolve(text: "", photoText: "washing machine E21"), .appliance)
        XCTAssertEqual(FaultAdvice.resolve(text: "E21", appliance: "Heat pump"), .climate)
        XCTAssertEqual(FaultAdvice.resolve(text: "異音", selected: .climate), .climate)
        XCTAssertEqual(FaultAdvice.resolve(text: "燃气泄漏", selected: .appliance), .gas)
        XCTAssertEqual(FaultAdvice.resolve(text: "sparks at outlet", selected: .plumbing), .electrical)
        XCTAssertEqual(FaultAdvice.resolve(text: "E21"), .unknown)
    }

    func testCalendarForecastCrossesYearAndIncludesOnlyTheSelectedHomesRecords() {
        let home = House(name: "Home")
        let other = House(name: "Other")
        let today = date(2026, 12, 27)
        let weekly = CareTask(homeID: home.id, title: "Inspect", cycle: Cycle(unit: .week), due: date(2026, 12, 29))
        let seasonal = CareTask(homeID: home.id, title: "Roof", cycle: Cycle(unit: .season, months: [1, 12]), due: date(2027, 1, 1))
        var paused = CareTask(homeID: home.id, title: "Paused", due: date(2027, 1, 1))
        paused.enabled = false
        let outsider = CareTask(homeID: other.id, title: "Other house", due: date(2027, 1, 1))
        let history = LogEntry(homeID: home.id, kind: .maintenance, day: date(2027, 1, 20), title: "Completed task")
        let warranty = ArchiveItem(homeID: home.id, kind: .appliance, name: "Washer", warranty: date(2027, 1, 31))
        let project = RenovationProject(homeID: home.id, name: "Work")
        let milestone = RenovationMilestone(projectID: project.id, title: "Finish", planned: date(2027, 1, 15))
        let archive = Archive(houses: [home, other], items: [warranty], tasks: [weekly, seasonal, paused, outsider],
                              log: [history], projects: [project], projectMilestones: [milestone])
        let events = CareCalendarEvent.month(date(2027, 1, 1), home: home.id, archive: archive, today: today)
        XCTAssertEqual(events.filter { $0.kind == .forecast && $0.subject == weekly.id }.map(\.day.day), [5, 12, 19, 26])
        XCTAssertEqual(events.first { $0.kind == .planned }?.subject, seasonal.id)
        XCTAssertEqual(events.first { $0.kind == .completed }?.subject, history.id)
        XCTAssertEqual(events.first { $0.kind == .warranty }?.subject, warranty.id)
        XCTAssertEqual(events.first { $0.kind == .project }?.projectID, project.id)
        XCTAssertFalse(events.contains { $0.subject == outsider.id || $0.subject == paused.id })
        XCTAssertEqual(Set(events.map(\.id)).count, events.count)
    }

    func testContractorTradeAndAreaFilterQuoteCurrencyComparisonAndBackup() throws {
        let home = House(name: "Home")
        let other = House(name: "Other")
        let contractor = LocalContractor(homeID: home.id, name: "West Plumbing", service: .plumbing, area: "Kawasaki", contact: "12345")
        let history = LogEntry(homeID: home.id, title: "Replace faucet", vendor: "Past Plumber", vendorContact: "12346")
        let foreign = LogEntry(homeID: other.id, title: "Replace faucet", vendor: "Other Plumber")
        let low = ServiceQuote(homeID: home.id, request: "Pipe repair", provider: "West", amount: 110, currency: "USD")
        let high = ServiceQuote(homeID: home.id, request: "pipe repair ", provider: "East", amount: 150, currency: "USD")
        let yen = ServiceQuote(homeID: home.id, request: "Pipe repair", provider: "North", amount: 3_000, currency: "JPY")
        let otherQuote = ServiceQuote(homeID: other.id, request: "Pipe repair", provider: "Other", amount: 90, currency: "USD")
        let archive = Archive(houses: [home, other], log: [history, foreign], contractors: [contractor], quotes: [high, yen, low, otherQuote])
        XCTAssertEqual(LocalContractor.matches(home: home.id, service: .plumbing, area: "kawa", archive: archive), [contractor])
        XCTAssertEqual(LocalContractor.matches(home: home.id, service: .plumbing, area: "", archive: archive).map(\.name), ["Past Plumber", "West Plumbing"])
        XCTAssertTrue(LocalContractor.matches(home: home.id, service: .electrical, area: "", archive: archive).isEmpty)
        let quotes = ServiceQuote.compare(archive.quotes ?? [], home: home.id)
        XCTAssertEqual(quotes.first { $0.currency == "USD" }?.quotes.map(\.id), [low.id, high.id])
        XCTAssertEqual(quotes.first { $0.currency == "JPY" }?.quotes.map(\.id), [yen.id])
        XCTAssertEqual(try Backup.decode(Backup.encode(archive)), archive)
        let copy = archive.detachedCopy(selectedHome: home.id)
        XCTAssertEqual(copy.archive.contractors?.first?.homeID, copy.selectedHome)
        XCTAssertNotEqual(copy.archive.contractors?.first?.id, contractor.id)
        try Backup.validate(copy.archive)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> CivilDay {
        CivilDay(year: year, month: month, day: day)!
    }
}
