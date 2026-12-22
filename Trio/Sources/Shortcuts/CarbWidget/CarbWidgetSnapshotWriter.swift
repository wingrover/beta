import Combine
import CoreData
import Foundation
import Swinject
import WidgetKit

/// Shares the latest glucose, and the bolus for each preset, with the carb widget through the app group, whenever
/// something they depend on changes. It only reads Core Data, so writing a snapshot cannot set itself off again.
/// Independent of LiveActivityManager, so the widget works with Live Activities off and before the first loop.
final class CarbWidgetSnapshotWriter: Injectable, SettingsObserver {
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var broadcaster: Broadcaster!

    /// Everything a dose is worked out from, apart from settings.
    private static let watchedEntities: Set<String> = [
        "GlucoseStored", "OrefDetermination", "PumpEventStored", "BolusStored", "CarbEntryStored"
    ]

    private let queue = DispatchQueue(label: "CarbWidgetSnapshotWriter.queue", qos: .userInitiated)
    private var subscriptions = Set<AnyCancellable>()
    @MainActor private var refreshTask: Task<Void, Never>?
    /// Compared with instead of the stored copy, whose decimals some iOS versions read back slightly changed.
    @MainActor private var written: CarbWidget.Snapshot?

    init(resolver: Resolver) {
        injectServices(resolver)
        broadcaster.register(SettingsObserver.self, observer: self)
        CoreDataStack.shared.entityChangePublisher
            .receive(on: queue)
            .filter { ids in ids.contains { Self.watchedEntities.contains($0.entity.name ?? "") } }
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
            refreshTask = Task { @MainActor in
                guard let store = CarbWidget.Store.shared else {
                    debug(.service, "\(DebuggingIdentifiers.failed) Carb widget: no app group, snapshot not written")
                    return
                }
                guard await self.writeGlucose(to: store) else { return }
                do {
                    // A loop saves several times in a row. Doses are worked out once it has been quiet for a second.
                    try await Task.sleep(for: .seconds(1))
                    // The writer starts before the app is ready, and the calculator must not.
                    try await AppReadiness.waitUntilReady()
                } catch { return }
                await self.writeDoses(to: store)
            }
        }
    }

    /// Glucose never waits for doses. Doses from before a new reading or loop are removed in the same write.
    @MainActor private func writeGlucose(to store: CarbWidget.Store) async -> Bool {
        do {
            let reading = try await latestReading()
            let loop = try await latestLoop()
            guard !Task.isCancelled else { return false }
            let settings = settingsManager.settings
            let snapshot = CarbWidget.Snapshot(
                reading: reading,
                units: settings.units.rawValue,
                high: settings.high,
                low: settings.low,
                target: loop.target ?? 100,
                colorScheme: settings.glucoseColorScheme.rawValue,
                maxCarbs: settings.maxCarbs,
                determinedAt: loop.date
            )
            let old = written ?? store.snapshot
            let new = snapshot.keepingDoses(from: old)
            guard new != old else { return true }
            store.snapshot = new
            written = new
            if new.looksDifferent(from: old) { WidgetCenter.shared.reloadTimelines(ofKind: CarbWidget.kind) }
            return true
        } catch {
            // The old snapshot stays and greys itself out once it is 10 minutes old.
            debug(.service, "\(DebuggingIdentifiers.failed) Carb widget: could not read glucose: \(error)")
            return false
        }
    }

    /// The widget isn't redrawn: it reads a dose only when an amount is tapped, and iOS redraws it then.
    @MainActor private func writeDoses(to store: CarbWidget.Store) async {
        let service = TrioApp.resolver.resolve(BolusOfferService.self)!
        var doses: [Int: BolusOffer] = [:]
        for grams in CarbWidget.presets {
            guard !Task.isCancelled else { return }
            doses[grams] = await service.offer(grams: grams)
        }
        // A cancelled task's doses may come from before the glucose now in the snapshot.
        guard !Task.isCancelled, var snapshot = written ?? store.snapshot, snapshot.doses != doses else { return }
        snapshot.doses = doses
        store.snapshot = snapshot
        written = snapshot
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

    /// The target the last loop used, for the dynamic colour scheme, and when it ran.
    private func latestLoop() async throws -> (target: Decimal?, date: Date?) {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "carbWidgetLatestLoop"
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: OrefDetermination.self,
            onContext: context,
            predicate: NSPredicate.predicateFor30MinAgoForDetermination,
            key: "deliverAt",
            ascending: false,
            fetchLimit: 1
        )
        return await context.perform {
            let latest = (results as? [OrefDetermination])?.first
            return (target: latest?.currentTarget?.decimalValue, date: latest?.deliverAt)
        }
    }
}
