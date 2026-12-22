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
        // Checked first only to save the work: `check` includes it.
        guard isAllowed else { return .none(.off) }
        let basis = await currentBasis()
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
        guard let reason = await check(units, basis: basis) else { return .dose(units) }
        // With carbs to dose for, no carbs in the result means the calculator failed, not that no bolus is needed.
        return .none(reason == .notNeeded && result.wholeCob <= 0 ? .noData : reason)
    }

    /// Every safety check, for any dose, such as one the user has edited. Nil means it passed.
    func check(units: Decimal) async -> BolusOffer.Reason? {
        await check(units, basis: await currentBasis())
    }

    private func check(_ units: Decimal, basis: Basis) async -> BolusOffer.Reason? {
        // One start for both checks on past boluses, so that none can fall between them.
        let weighedSince = Date().addingTimeInterval(-Double(BolusSafetyEvaluator.recentBolusWindowMinutes * 60))
        var iobKnown = basis.isComplete && iobService.currentIOB != nil
        var bolusSinceLoop = false
        if let determinedAt = basis.determinedAt {
            do {
                let boluses = try await boluses(since: determinedAt.addingTimeInterval(-BolusOffer.historyDelay))
                bolusSinceLoop = BolusOffer.hasMissedBolus(boluses, determinedAt: determinedAt, weighedSince: weighedSince)
            } catch {
                debug(.service, "\(DebuggingIdentifiers.failed) Bolus offer: could not read past boluses: \(error)")
                iobKnown = false
            }
        }

        let decision = BolusOffer.decide(
            BolusOffer.Inputs(
                allowed: isAllowed,
                glucoseDate: basis.glucoseDate,
                loopDate: basis.loopDate,
                iobKnown: iobKnown,
                pumpReady: isPumpReady,
                bolusSinceLoop: bolusSinceLoop,
                recommended: units
            ),
            now: Date()
        )
        if case let .none(reason) = decision { return reason }

        do {
            switch try await bolusSafetyValidator.validate(bolusAmount: units, lookbackStart: weighedSince) {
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

    /// Asks the pump for a bolus, once, and reports as soon as the outcome is known. The caller must have checked the dose.
    /// `mayStart` is asked at the last moment before the pump command.
    func bolus(_ units: Decimal, mayStart: () -> Bool, report: @escaping (BolusResult) -> Void) async {
        guard isAllowed else { return report(.notGiven(reason: BolusOffer.Reason.off.text)) }
        // enactBolus rounds down without saying so, and the report would then claim more than was given.
        guard let pump = apsManager.pumpManager,
              let amount = BolusOffer.deliverable(units, rounding: { pump.roundToSupportedBolusVolume(units: $0) })
        else { return report(.notGiven(reason: BolusOffer.Reason.pumpBusy.text)) }

        // The pump's own code may wait for Bluetooth before it sends the command. Asking iOS to keep Beta running
        // makes it much less likely that Beta is suspended there and sends the command late.
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = await UIApplication.shared.beginBackgroundTask(withName: "Bolus offer") {
            if taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
                taskID = .invalid
            }
        }

        // Nothing may be awaited between these two lines.
        if mayStart() {
            await apsManager.enactBolus(amount: amount, isSMB: false) { success, message in
                report(BolusResult(enacted: success, message: message))
            }
        } else {
            report(.tooLate)
        }

        if taskID != .invalid {
            await UIApplication.shared.endBackgroundTask(taskID)
            taskID = .invalid
        }
    }

    // MARK: - Reading

    private var isPumpReady: Bool {
        guard let status = apsManager.pumpManager?.status.pumpStatus else { return false }
        return !status.bolusing && !status.suspended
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
                return BolusOffer.PastBolus(date: timestamp, isSMB: event.bolus?.isSMB ?? false)
            }
        }
    }
}
