import CrewbaseCore
import Foundation

/// Phase 6: the Usage screen's filters and report (PRD 7.8, 7.13, 7.14).
extension AppModel {
    /// Usage's space filter: the agents list's choice until changed on Usage (or a ring sets All).
    var usageSpaceFilter: SpaceFilter {
        get { usageSpaceOverride ?? spaceFilter }
        set {
            usageSpaceOverride = newValue
            if let id = usageAgentId, !agents(in: newValue).contains(where: { $0.id == id }) { usageAgentId = nil }
        }
    }

    /// The account a usage ring filtered to, while it still exists.
    var usageAccount: Account? {
        guard let id = usageAccountId else { return nil }
        return accounts.first { $0.id == id }
    }

    /// Agents offered by the Agent filter: the space's agents, plus the chosen one if it lives elsewhere now
    /// (its runs may still be recorded in this space).
    var usageAgentOptions: [Agent] {
        var options = agents(in: usageSpaceFilter)
        if let id = usageAgentId, !options.contains(where: { $0.id == id }), let chosen = agent(id: id) {
            options.append(chosen)
        }
        return options
    }

    var usageFilter: UsageFilter {
        let space: UsageSpaceScope = switch usageSpaceFilter {
        case .all: .all
        case .personal: .personal
        case .space(let id): .space(id)
        }
        return UsageFilter(days: usageDays, agentId: usageAgentId, space: space,
                           account: usageAccount.map(UsageAccountFilter.init(account:)),
                           now: Date(), calendar: scheduleCalendar)
    }

    /// Changes whenever the query changes, so the screen reloads (and re-subscribes) for it.
    var usageQueryKey: String {
        [String(usageDays), usageAgentId ?? "-", usageSpaceFilter.rawValue, usageAccount?.id ?? "-"].joined(separator: "|")
    }

    var usageFiltersActive: Bool {
        usageAgentId != nil || usageAccount != nil || usageSpaceFilter != .all
    }

    func clearUsageFilters() {
        usageAgentId = nil
        usageAccountId = nil
        usageSpaceOverride = .all
    }

    /// Runs the aggregates off the main thread; a newer request wins over an older one still running.
    func refreshUsage() {
        guard let db = database else { return }
        usageGeneration += 1
        let generation = usageGeneration
        let filter = usageFilter
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try db.usageReport(filter) }
            }.value
            guard let self, generation == self.usageGeneration else { return }
            switch result {
            case .success(let report):
                self.usageReport = report
                self.usageError = nil
                log.info("Usage report days=\(filter.days) space=\(String(describing: filter.space), privacy: .public) agent=\(filter.agentId ?? "-", privacy: .public) account=\(filter.account?.accountId ?? "-", privacy: .public) runs=\(report.totals.runs) cost=\(report.totals.costUsd, format: .fixed(precision: 6)) tokens=\(report.totals.tokens)")
            case .failure(let error):
                self.usageError = error.localizedDescription
                log.error("Usage report failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Reloads for the current filters now and whenever a run starts or finishes. Ends when the screen
    /// goes away (the view's task is cancelled).
    func watchUsage() async {
        guard let db = database else { return }
        do {
            for try await _ in db.observeRunActivity() {
                refreshUsage()
            }
        } catch {
            log.error("Run observation failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
