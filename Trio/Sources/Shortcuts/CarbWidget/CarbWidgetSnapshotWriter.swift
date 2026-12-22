import Combine
import CoreData
import Foundation
import Swinject
import WidgetKit

/// Shares the latest glucose with the carb widget through the app group, on every glucose or settings change.
/// Independent of LiveActivityManager, so the widget works with Live Activities off and before the first loop.
final class CarbWidgetSnapshotWriter: Injectable, SettingsObserver {
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var broadcaster: Broadcaster!

    private let queue = DispatchQueue(label: "CarbWidgetSnapshotWriter.queue", qos: .userInitiated)
    private var subscriptions = Set<AnyCancellable>()
    @MainActor private var refreshTask: Task<Void, Never>?

    init(resolver: Resolver) {
        injectServices(resolver)
        broadcaster.register(SettingsObserver.self, observer: self)
        CoreDataStack.shared.entityChangePublisher
            .receive(on: queue)
            .filteredByEntityName("GlucoseStored")
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
        refresh()
    }

    func settingsDidChange(_: TrioSettings) {
        refresh()
    }

    private func refresh() {
        Task { @MainActor in
            // Newest request wins, so an older fetch can never overwrite a newer one.
            refreshTask?.cancel()
            refreshTask = Task { @MainActor in await self.writeSnapshot() }
        }
    }

    @MainActor private func writeSnapshot() async {
        guard let store = CarbWidget.Store.shared else {
            debug(.service, "\(DebuggingIdentifiers.failed) Carb widget: no app group, snapshot not written")
            return
        }
        do {
            let reading = try await latestReading()
            let target = try await currentTarget()
            guard !Task.isCancelled else { return }
            let settings = settingsManager.settings
            let snapshot = CarbWidget.Snapshot(
                reading: reading,
                units: settings.units.rawValue,
                high: settings.high,
                low: settings.low,
                target: target ?? 100,
                colorScheme: settings.glucoseColorScheme.rawValue,
                maxCarbs: settings.maxCarbs
            )
            guard store.snapshot != snapshot else { return }
            store.snapshot = snapshot
            WidgetCenter.shared.reloadTimelines(ofKind: CarbWidget.kind)
        } catch {
            // The old snapshot stays and greys itself out once it is 10 minutes old.
            debug(.service, "\(DebuggingIdentifiers.failed) Carb widget: could not read glucose: \(error)")
        }
    }

    private func latestReading() async throws -> CarbWidget.Reading? {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "carbWidgetLatestReading"
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSPredicate.predicateForSixHoursAgo,
            key: "date",
            ascending: false,
            fetchLimit: 2
        )
        return await context.perform {
            guard let rows = results as? [GlucoseStored], let latest = rows.first, let date = latest.date else { return nil }
            let previous = rows.dropFirst().first.flatMap { row in
                row.date.map { (glucose: Int(row.glucose), date: $0) }
            }
            return CarbWidget.Reading(
                glucose: Int(latest.glucose), date: date, trend: latest.directionEnum?.symbol, previous: previous
            )
        }
    }

    /// The target the last loop used, for the dynamic colour scheme.
    private func currentTarget() async throws -> Decimal? {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "carbWidgetCurrentTarget"
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: OrefDetermination.self,
            onContext: context,
            predicate: NSPredicate.predicateFor30MinAgoForDetermination,
            key: "deliverAt",
            ascending: false,
            fetchLimit: 1
        )
        return await context.perform {
            (results as? [OrefDetermination])?.first?.currentTarget?.decimalValue
        }
    }
}
