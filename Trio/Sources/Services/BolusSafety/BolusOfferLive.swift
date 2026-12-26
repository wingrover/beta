import CoreData
import Foundation
import LoopKit
import LoopKitUI
import Swinject
import UIKit

/// Connects the rules in `BolusOffer` to Beta's calculator, storage and pump. For boluses confirmed outside Beta's own
/// screens: the carb widget, and later the Garmin app.
final class BolusOfferService: Injectable {
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var apsManager: APSManager!
    @Injected() private var glucoseStorage: GlucoseStorage!
    @Injected() private var iobService: IOBService!
    @Injected() private var calculator: BolusCalculationManager!
    @Injected() private var bolusSafetyValidator: BolusSafetyValidator!

    init(resolver: Resolver) {
        injectServices(resolver)
    }

    /// What the calculator works from. Read before it runs: if newer data arrives meanwhile, the checks then judge the
    /// older data, which can only refuse more.
    private struct Basis {
        /// The loop's last figures, whose insulin on board the calculator uses. Nil if there are none it would accept.
        var determinedAt: Date?
        /// The calculator reads a missing insulin on board as 0, so it must be checked here.
        var isComplete = false
        var glucoseDate: Date?
        var loopDate: Date
    }

    private var isAllowed: Bool { settingsManager.settings.bolusShortcut == .limitWithSafetyChecks }

    /// Beta's recommended bolus for these carbs, if every safety check passes.
    func offer(grams: Int) async -> BolusOffer {
        await offer(grams: grams, basis: await currentBasis(), ahead: false)
    }

    /// Offers to show later, with the past boluses that then decide whether each still stands. Nil if cancelled.
    func offersAhead(for presets: [Int]) async -> (offers: [Int: BolusOffer], history: BolusOffer.History)? {
        let basis = await currentBasis()
        let history = await pastBoluses(determinedAt: basis.determinedAt)
        var offers: [Int: BolusOffer] = [:]
        for grams in presets {
            guard !Task.isCancelled else { return nil }
            offers[grams] = await offer(grams: grams, basis: basis, ahead: true)
            if history == nil, case .dose = offers[grams] { offers[grams] = BolusOffer.none(.noData) }
        }
        return (offers, history ?? BolusOffer.History(determinedAt: .distantPast, boluses: []))
    }

    private func offer(grams: Int, basis: Basis, ahead: Bool) async -> BolusOffer {
        // Checked first only to save the work: `check` includes it.
        guard isAllowed else { return .none(.off) }
        let result = await calculator.handleBolusCalculation(
            carbs: Decimal(grams),
            useFattyMealCorrection: false,
            useSuperBolus: false,
            lastLoopDate: basis.loopDate,
            // nil makes the calculator read the prediction itself, and recommend 0 if it is missing.
            minPredBG: nil,
            simulatedCOB: nil,
            isBackdated: false
        )
        // Rounded once more by the pump, as the meal screen does, so both show the same dose.
        let units = BolusOffer.cleaned(apsManager.roundBolus(amount: result.insulinCalculated))
        guard let reason = await check(units, basis: basis, ahead: ahead) else { return .dose(units) }
        // With carbs to dose for, no carbs in the result means the calculator failed, not that no bolus is needed.
        return .none(reason == .notNeeded && result.wholeCob <= 0 ? .noData : reason)
    }

    /// Every safety check, for any dose, such as one the user has edited. Nil means it passed.
    func check(units: Decimal) async -> BolusOffer.Reason? {
        await check(units, basis: await currentBasis(), ahead: false)
    }

    /// Working `ahead` leaves out what can change before the tap: past boluses, and a bolus in progress.
    private func check(_ units: Decimal, basis: Basis, ahead: Bool) async -> BolusOffer.Reason? {
        let history = ahead ? nil : await pastBoluses(determinedAt: basis.determinedAt)
        let now = Date()
        let decision = BolusOffer.decide(
            BolusOffer.Inputs(
                allowed: isAllowed,
                glucoseDate: basis.glucoseDate,
                loopDate: basis.loopDate,
                iobKnown: basis.isComplete && iobService.currentIOB != nil && (ahead || history != nil),
                pumpRefusal: BolusOffer.refusal(pumpState, ahead: ahead),
                bolusSinceLoop: history?.blocks(units, at: now) ?? false,
                recommended: units
            ),
            now: now
        )
        if case let .none(reason) = decision { return reason }

        do {
            // Looking back from the far future finds no recent bolus, which leaves that part to the tap.
            let lookback = ahead ? Date.distantFuture : now.addingTimeInterval(-BolusOffer.recentWindow)
            switch try await bolusSafetyValidator.validate(bolusAmount: units, lookbackStart: lookback) {
            case .allowed: return nil
            case .rejected(.exceedsMaxBolus): return .maxBolus
            case .rejected(.exceedsMaxIOB): return .maxIOB
            case .rejected(.iobUnavailable): return .noData
            case .rejected(.recentBolusWithinWindow): return .recentBolus
            }
        } catch {
            debug(.service, "\(DebuggingIdentifiers.failed) Bolus offer: safety check failed: \(error)")
            return .noData
        }
    }

    /// The meal screen's last check, just before it saves anything. Nil means the dose may be given. The screen checks the
    /// age of its glucose and loop itself.
    ///
    /// A dose the user typed is only refused if the pump plainly can't give it. For Beta's own dose, `determinedAt` says
    /// which loop result it was worked out from: a newer one means it is out of date.
    func mealScreenRefusal(_ units: Decimal, isTyped: Bool, determinedAt: Date?) async -> BolusOffer.Reason? {
        if isTyped {
            var pump = pumpState
            pump?.isUncertain = false
            return BolusOffer.refusal(pump, ahead: false)
        }

        let basis = await currentBasis()
        guard basis.isComplete, let history = await pastBoluses(determinedAt: basis.determinedAt) else { return .noData }
        guard basis.determinedAt == determinedAt else { return .notReady }
        if let reason = BolusOffer.refusal(pumpState, ahead: false) { return reason }
        return history.blocks(units, at: Date()) ? .recentBolus : nil
    }

    /// Asks the pump for a bolus, once, and reports as soon as the outcome is known. The caller must have checked the dose.
    /// `mayStart` is asked at the last moment before the pump command.
    func bolus(_ units: Decimal, mayStart: () -> Bool, report: @escaping (BolusResult) -> Void) async {
        let sender = BolusSender(
            isAllowed: { self.isAllowed },
            pump: { self.pumpState },
            roundForPump: { self.apsManager.pumpManager?.roundToSupportedBolusVolume(units: $0) ?? 0 },
            history: { await self.pastBoluses(determinedAt: await self.currentBasis().determinedAt) },
            enact: { amount, callback in
                await self.apsManager.enactBolus(amount: amount, isSMB: false, callback: callback)
            }
        )

        // The pump's own code may wait for Bluetooth before it sends the command. Asking iOS to keep Beta running
        // makes it much less likely that Beta is suspended there and sends the command late.
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = await UIApplication.shared.beginBackgroundTask(withName: "Bolus offer") {
            if taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
                taskID = .invalid
            }
        }

        await sender.send(units, mayStart: mayStart, report: report)

        if taskID != .invalid {
            await UIApplication.shared.endBackgroundTask(taskID)
            taskID = .invalid
        }
    }

    // MARK: - Reading

    private var pumpState: BolusOffer.PumpState? {
        guard let status = apsManager.pumpManager?.status else { return nil }
        let pumpStatus = status.pumpStatus
        return BolusOffer.PumpState(
            isBolusing: pumpStatus.bolusing,
            isSuspended: pumpStatus.suspended,
            isUncertain: status.deliveryIsUncertain
        )
    }

    /// Nil if the loop has no figures the calculator would use, or the boluses can't be read.
    private func pastBoluses(determinedAt: Date?) async -> BolusOffer.History? {
        guard let determinedAt else { return nil }
        do {
            let start = BolusOffer.History.start(determinedAt: determinedAt, now: Date())
            return BolusOffer.History(determinedAt: determinedAt, boluses: try await boluses(since: start))
        } catch {
            debug(.service, "\(DebuggingIdentifiers.failed) Bolus offer: could not read past boluses: \(error)")
            return nil
        }
    }

    private func currentBasis() async -> Basis {
        var basis = Basis(glucoseDate: glucoseStorage.lastGlucoseDate(), loopDate: apsManager.lastLoopDate)
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "bolusOfferBasis"
        do {
            // The same fetch as the calculator's.
            let results = try await CoreDataStack.shared.fetchEntitiesAsync(
                ofType: OrefDetermination.self,
                onContext: context,
                predicate: NSPredicate.predicateFor30MinAgoForDetermination,
                key: "deliverAt",
                ascending: false,
                fetchLimit: 1
            )
            let (date, isComplete) = await context.perform { () -> (Date?, Bool) in
                guard let latest = (results as? [OrefDetermination])?.first else { return (nil, false) }
                return (latest.deliverAt, latest.iob != nil && latest.minPredBGFromReason != nil)
            }
            basis.determinedAt = date
            basis.isComplete = date != nil && isComplete
        } catch {
            debug(.service, "\(DebuggingIdentifiers.failed) Bolus offer: could not read the last loop: \(error)")
        }
        return basis
    }

    private func boluses(since date: Date) async throws -> [BolusOffer.PastBolus] {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "bolusOfferPastBoluses"
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: context,
            predicate: NSPredicate(
                format: "type == %@ AND timestamp > %@", PumpEventStored.EventType.bolus.rawValue, date as NSDate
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
                guard let timestamp = event.timestamp else { return nil }
                return BolusOffer.PastBolus(
                    date: timestamp,
                    units: event.bolus?.amount?.decimalValue ?? 0,
                    isSMB: event.bolus?.isSMB ?? false
                )
            }
        }
    }
}
