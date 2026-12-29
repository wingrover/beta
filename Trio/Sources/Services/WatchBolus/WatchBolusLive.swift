import Combine
import CoreData
import Foundation
import LoopKit
import LoopKitUI
import Swinject
import UIKit

/// Beta's side of the watch bolus app: the one `WatchBolusService`, connected to the pump, storage and settings.
/// Make only one, because its ledger must be the only one, and only once Core Data is ready.
final class WatchBolusConnection {
    private let service: WatchBolusService
    private let progressQueue = WatchBolusProgressQueue()
    private let sendProgress: ([String: Any]) -> Void
    private var subscriptions = Set<AnyCancellable>()

    /// `sendProgress` gets what becomes of a dose after its `give` was answered. It is called on any thread.
    init(resolver: Resolver, sendProgress: @escaping ([String: Any]) -> Void) {
        let queue = progressQueue
        let uncertainty = WatchBolusUncertainty()
        let service = WatchBolusService(
            ledger: WatchBolusConnection.makeLedger(),
            actions: .live(
                resolver: resolver,
                waitForProgress: { await queue.waitUntilHandled() },
                uncertainty: uncertainty
            ),
            now: { Date() }
        )
        self.service = service
        self.sendProgress = sendProgress

        queue.start { fraction in await service.progress(fraction, reply: sendProgress) }
        // No `receive(on:)`: each value joins the queue before `send` returns. So the 0 that APSManager sends just before
        // it says a bolus was accepted is already waiting when it does. The first value is only the last one from before.
        resolver.resolve(APSManager.self)!.bolusProgress.dropFirst()
            .sink { queue.add($0) }
            .store(in: &subscriptions)

        // Dana and Medtrum pumps say this when the connection drops during a bolus, just before they report the whole
        // dose as given. No `receive(on:)` here either, so it is noted before that report can be read.
        resolver.resolve(DeviceDataManager.self)!.errorSubject
            .sink { error in
                guard case .uncertainDelivery? = error as? PumpManagerError else { return }
                uncertainty.note(at: Date())
            }
            .store(in: &subscriptions)
    }

    /// Answers one request. After a `give`, returns once its dose is over.
    func handle(_ request: WatchBolus.Request, reply: @escaping ([String: Any]) -> Void) async {
        await service.handle(request, reply: reply)
        if case let .give(id, _, _, _) = request { await follow(id) }
    }

    /// Keeps Beta running while the dose is delivered, and settles it if its progress never comes.
    /// Returns at once if the pump didn't accept it.
    private func follow(_ id: String) async {
        let background = await BackgroundTime("Watch bolus dose")
        while await service.checkOnDose(id: id, reply: sendProgress) {
            try? await Task.sleep(for: .seconds(5))
        }
        background.end()
    }

    private static func makeLedger() -> WatchBolusLedger {
        let folder = URL.applicationSupportDirectory.appendingPathComponent("WatchBolus", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            // Without its folder the ledger can't write, so it makes no offers and no dose can follow.
            debug(.watchManager, "\(DebuggingIdentifiers.failed) Watch bolus: could not make the ledger's folder: \(error)")
        }
        return WatchBolusLedger(file: folder.appendingPathComponent("ledger.json"), now: { Date() })
    }
}

extension WatchBolusActions {
    /// `waitForProgress` returns once the service has handled all the pump progress sent so far.
    static func live(
        resolver: Resolver,
        waitForProgress: @escaping () async -> Void,
        uncertainty: WatchBolusUncertainty
    ) -> WatchBolusActions {
        let settingsManager = resolver.resolve(SettingsManager.self)!
        let apsManager = resolver.resolve(APSManager.self)!
        let iobService = resolver.resolve(IOBService.self)!
        let bolusOffers = resolver.resolve(BolusOfferService.self)!

        return WatchBolusActions(
            status: {
                let reading = await newestGlucose()
                // Read before the insulin on board: if a loop finishes in between, the date can only be too old.
                let loopDate = apsManager.lastLoopDate
                let settings = settingsManager.settings
                let maxBolus = settingsManager.pumpSettings.maxBolus
                let pump = apsManager.pumpManager
                let pumpStatus = pump?.status.pumpStatus
                let volumes = pump?.supportedBolusVolumes ?? []
                return WatchBolusStatus(
                    glucose: reading?.glucose,
                    glucoseDate: reading?.date,
                    trend: reading?.trend ?? "",
                    mmol: settings.units == .mmolL,
                    iob: iobService.currentIOB,
                    loopDate: loopDate,
                    step: WatchBolus.step(volumes: volumes, maxBolus: maxBolus),
                    maxBolus: WatchBolus.largestDose(volumes: volumes, maxBolus: maxBolus),
                    maxCarbs: settings.maxCarbs,
                    allowed: settings.bolusShortcut == .limitWithSafetyChecks,
                    pumpBusy: pumpStatus.map { $0.bolusing || $0.suspended } ?? true
                )
            },
            suggest: { grams in WatchBolusSuggestion(await bolusOffers.offer(grams: grams)) },
            check: { units in
                // The pump call refuses a dose the pump would round. Checked here too, so that no carbs are saved for it.
                guard let pump = apsManager.pumpManager,
                      BolusOffer.deliverable(units, rounding: { pump.roundToSupportedBolusVolume(units: $0) }) != nil
                else { return .pumpBusy }
                return await bolusOffers.check(units: units).map { WatchBolus.Reason($0) }
            },
            saveCarbs: { grams in
                _ = try await CarbPresetIntentRequest().addCarbs(grams, 0, 0, Date(), "Via Garmin", false)
            },
            enact: { units, mayStart in
                // No time limit: if the pump never answers, the dose may have been given, so the watch app stays locked
                // until Beta restarts.
                let answer = await WatchBolus.firstAnswer(ifNone: WatchBolusEnact.unknown) { answer in
                    await bolusOffers.bolus(units, mayStart: mayStart, report: { answer(WatchBolusEnact($0)) })
                }
                // Otherwise the progress of a bolus that ended just before ours could still be taken for ours.
                if answer == .accepted { await waitForProgress() }
                return answer
            },
            cancel: {
                // Calls nothing back if the pump isn't bolusing.
                await WatchBolus.firstAnswer(ifNone: false) { answer in
                    await apsManager.cancelBolus { success, _ in answer(success) }
                }
            },
            finishedDose: { entry in
                // While the pump is busy or unsure, its history may not be finished.
                guard let status = apsManager.pumpManager?.status,
                      !status.pumpStatus.bolusing, !status.deliveryIsUncertain else { return nil }
                do {
                    let history = try await boluses(around: entry)
                    // Looked at last, because the pump says it is unsure before it reports the dose.
                    return uncertainty.covers(entry) ? nil : WatchBolus.given(for: entry, in: history)
                } catch {
                    debug(.watchManager, "\(DebuggingIdentifiers.failed) Watch bolus: could not read pump history: \(error)")
                    return nil
                }
            },
            // No pump counts as not bolusing. Otherwise removing a pod could leave a dose unsettled for good.
            pumpIsBolusing: { apsManager.pumpManager?.status.pumpStatus.bolusing ?? false }
        )
    }

    /// Nil if there is none, or it has no date: without one there is no telling how old it is.
    private static func newestGlucose() async -> (glucose: Int, date: Date, trend: String?)? {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "watchBolusGlucose"
        do {
            let results = try await CoreDataStack.shared.fetchEntitiesAsync(
                ofType: GlucoseStored.self,
                onContext: context,
                predicate: NSPredicate.glucose,
                key: "date",
                ascending: false,
                fetchLimit: 1
            )
            return await context.perform { () -> (glucose: Int, date: Date, trend: String?)? in
                guard let newest = (results as? [GlucoseStored])?.first, let date = newest.date else { return nil }
                return (Int(newest.glucose), date, newest.direction)
            }
        } catch {
            debug(.watchManager, "\(DebuggingIdentifiers.failed) Watch bolus: could not read glucose: \(error)")
            return nil
        }
    }

    /// Every bolus in the pump's history from around the time of this dose.
    static func boluses(
        around entry: WatchBolus.Entry,
        in stack: CoreDataStack = .shared
    ) async throws -> [WatchBolus.HistoryBolus] {
        let window = WatchBolus.historyWindow(for: entry)
        let context = stack.newTaskContext()
        context.name = "watchBolusHistory"
        let results = try await stack.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: context,
            predicate: NSPredicate(
                format: "type == %@ AND timestamp >= %@ AND timestamp <= %@",
                PumpEventStored.EventType.bolus.rawValue, window.lowerBound as NSDate, window.upperBound as NSDate
            ),
            key: "timestamp",
            ascending: true,
            relationshipKeyPathsForPrefetching: ["bolus"]
        )
        return try await context.perform {
            guard let events = results as? [PumpEventStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }
            return events.compactMap { event in
                guard let date = event.timestamp, let bolus = event.bolus else { return nil }
                return WatchBolus.HistoryBolus(
                    date: date,
                    programmed: bolus.programmedAmount?.decimalValue,
                    amount: bolus.amount?.decimalValue,
                    isSMB: bolus.isSMB,
                    isExternal: bolus.isExternal,
                    isMutable: event.isMutable
                )
            }
        }
    }
}

/// Asks iOS to keep Beta running until `end` is called or iOS says the time is up.
@MainActor final class BackgroundTime {
    private var taskID = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        // iOS ends an app that doesn't give the time back when asked, so this must not wait for anything.
        taskID = UIApplication.shared.beginBackgroundTask(withName: name) { self.giveBack() }
    }

    /// Can be called from any thread, and more than once.
    nonisolated func end() {
        Task { @MainActor in self.giveBack() }
    }

    private func giveBack() {
        guard taskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(taskID)
        taskID = .invalid
    }
}
