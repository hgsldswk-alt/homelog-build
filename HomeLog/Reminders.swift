import Foundation
import UserNotifications

@MainActor
final class Reminders {
    private let center = UNUserNotificationCenter.current()
    private var work: Task<Void, Never>?
    private var clearing: Task<Void, Never>?

    func waitForWork() async {
        await work?.value
        await clearing?.value
    }

    func isDenied() async -> Bool {
        if Launch.testing { return Launch.arguments.contains("-notify-denied") }
        return await center.notificationSettings().authorizationStatus == .denied
    }

    func authorize() async throws -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined { return try await center.requestAuthorization(options: [.alert, .sound, .badge]) }
        return status == .authorized || status == .provisional || status == .ephemeral
    }

    func clearDelivered(for homes: [UUID]) {
        guard !Launch.testing, !homes.isEmpty else { return }
        let prefixes = homes.map { "homelog.\($0)." }
        let previous = clearing
        clearing = Task {
            await previous?.value
            let pending = await self.center.pendingNotificationRequests()
            self.center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { id in
                prefixes.contains { id.hasPrefix($0) }
            })
            let delivered = await self.center.deliveredNotifications()
            let ids = delivered.map { $0.request.identifier }.filter { id in
                prefixes.contains { id.hasPrefix($0) }
            }
            self.center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    func sync(tasks: [CareTask], warranties: [WarrantyDeadline], enabled: Bool, pro: Bool) {
        guard !Launch.testing else { return }
        let previous = work
        let pendingClear = clearing
        previous?.cancel()
        work = Task {
            await previous?.value
            await pendingClear?.value
            guard !Task.isCancelled else { return }
            let pending = await self.center.pendingNotificationRequests()
            guard !Task.isCancelled else { return }
            self.center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix("homelog.") })
            guard enabled else { return }
            let status = await self.center.notificationSettings().authorizationStatus
            guard !Task.isCancelled, status == .authorized || status == .provisional || status == .ephemeral else { return }
            let now = Date()
            let calendar = Calendar(identifier: .gregorian)
            let care = tasks.filter { $0.enabled && $0.reminders }.flatMap { task -> [(CareTask, Date)] in
                let cutoff = max(now, task.snoozeUntil ?? now)
                var dueDates: [(CareTask, Date)] = Set([0] + (pro ? task.leadDays : Array(task.leadDays.prefix(1)))).compactMap { offset in
                    let day = task.due.adding(.day, -offset)
                    guard let fire = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day.date),
                          fire > cutoff else { return nil }
                    return (task, fire)
                }
                if let snooze = task.snoozeUntil, snooze > now { dueDates.append((task, snooze)) }
                return dueDates
            }.map { task, fire in
                (fire: fire, key: "\(task.homeID).\(task.id)", title: L.t("next"), body: task.title)
            }
            let warranty = warranties.flatMap { value in
                value.reminderDays.compactMap { day -> (fire: Date, key: String, title: String, body: String)? in
                    guard let fire = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day.date), fire > now else { return nil }
                    return (fire, "\(value.item.homeID).warranty.\(value.id)", L.t("warranty.reminder"),
                            L.f("warranty.notification", value.item.name, value.expires.formatted))
                }
            }
            let dates = (care + warranty).sorted { ($0.fire, $0.key) < ($1.fire, $1.key) }
            var scheduled: Set<String> = []
            for (fire, key, title, body) in dates {
                guard !Task.isCancelled else { return }
                let identifier = "homelog.\(key).\(Int(fire.timeIntervalSince1970))"
                guard scheduled.insert(identifier).inserted else { continue }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, fire.timeIntervalSinceNow), repeats: false)
                do {
                    try await self.center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
                } catch {
                    NSLog("HomeLog notification schedule failed: %@", error.localizedDescription)
                }
                if scheduled.count >= 64 { break }
            }
        }
    }
}
