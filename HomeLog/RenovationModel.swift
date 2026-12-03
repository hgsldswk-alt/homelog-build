import Foundation

extension HomeModel {
    var projects: [RenovationProject] { archive.projects.filter { $0.homeID == house.id } }

    var canAddProject: Bool { canStartProject(excluding: nil) }

    private func canStartProject(excluding id: UUID?) -> Bool {
        let active = archive.projects.filter {
            $0.id != id && $0.status == .active && isOwnedHome($0.homeID)
        }.count
        return entitlement.allowsAdding(to: active, limit: Entitlement.freeActiveProjects)
    }

    func isOwnedHome(_ id: UUID) -> Bool {
        let role = state.shares?[id]?.role
        return role != .viewer && role != .editor
    }

    func createProject() {
        guard ownsHouse else { show(HomeError.readOnly); return }
        guard canAddProject else { present(.paywall); return }
        present(.project(RenovationProject(homeID: house.id)))
    }

    func saveProject(_ project: RenovationProject) throws {
        let current = archive.projects.first { $0.id == project.id }
        guard project.homeID == house.id, ownsHouse, (current?.homeID ?? project.homeID) == project.homeID
        else { throw HomeError.readOnly }
        guard project.finished.map({ $0 <= day }) ?? true else { throw HomeError.invalid }
        if project.status == .active, current?.status != .active, !canStartProject(excluding: project.id) {
            throw HomeError.premium
        }
        try mutate { Self.upsert(project, in: &$0.projects) }
    }

    func deleteProject(_ id: UUID) throws {
        guard ownsHouse, projects.contains(where: { $0.id == id }) else { throw HomeError.readOnly }
        try mutate { $0.removeProject(id) }
    }

    func projectForEditing(_ id: UUID) throws -> RenovationProject {
        guard let project = archive.projects.first(where: { $0.id == id && $0.homeID == house.id })
        else { throw HomeError.missing }
        guard canEditHome(project.homeID) else { throw HomeError.readOnly }
        return project
    }

    func saveProjectTask(_ value: RenovationTask) throws {
        _ = try projectForEditing(value.projectID)
        guard !archive.projectTasks.contains(where: { $0.id == value.id && $0.projectID != value.projectID })
        else { throw HomeError.invalid }
        try mutate { archive in
            var ordered = archive.projectTasks.filter { $0.projectID == value.projectID && $0.id != value.id }
                .sorted { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
            ordered.insert(value, at: min(max(0, value.order), ordered.count))
            for (index, var task) in ordered.enumerated() {
                task.order = index
                Self.upsert(task, in: &archive.projectTasks)
            }
        }
    }

    func toggleProjectTask(_ value: RenovationTask) throws {
        guard var latest = archive.projectTasks.first(where: { $0.id == value.id && $0.projectID == value.projectID })
        else { throw HomeError.missing }
        latest.done = latest.done == nil ? day : nil
        _ = try projectForEditing(value.projectID)
        try mutate { Self.upsert(latest, in: &$0.projectTasks) }
    }

    func saveProjectBudget(_ value: RenovationBudgetItem) throws {
        _ = try projectForEditing(value.projectID)
        guard !archive.projectBudget.contains(where: { $0.id == value.id && $0.projectID != value.projectID })
        else { throw HomeError.invalid }
        try mutate { Self.upsert(value, in: &$0.projectBudget) }
    }

    func saveProjectMilestone(_ value: RenovationMilestone) throws {
        _ = try projectForEditing(value.projectID)
        guard !archive.projectMilestones.contains(where: { $0.id == value.id && $0.projectID != value.projectID })
        else { throw HomeError.invalid }
        try mutate { Self.upsert(value, in: &$0.projectMilestones) }
    }

    func deleteProjectTask(_ value: RenovationTask) throws {
        _ = try projectForEditing(value.projectID)
        try mutate { $0.projectTasks.removeAll { $0.id == value.id && $0.projectID == value.projectID } }
    }

    func deleteProjectBudget(_ value: RenovationBudgetItem) throws {
        _ = try projectForEditing(value.projectID)
        try mutate { $0.projectBudget.removeAll { $0.id == value.id && $0.projectID == value.projectID } }
    }

    func deleteProjectMilestone(_ value: RenovationMilestone) throws {
        _ = try projectForEditing(value.projectID)
        try mutate { $0.projectMilestones.removeAll { $0.id == value.id && $0.projectID == value.projectID } }
    }

    static func upsert<T: Identifiable>(_ value: T, in values: inout [T]) {
        if let index = values.firstIndex(where: { $0.id == value.id }) { values[index] = value }
        else { values.append(value) }
    }
}
