import Combine
import CoreData
import Foundation
import LocalAuthentication
import LoopKit
import Observation
import SwiftUI
import Swinject
import UIKit

extension Treatments {
    /// The parts of Beta that working out and giving a dose needs, passed in so that they can be tested.
    struct MealServices {
        var now: () -> Date = { Date() }
        let lastLoopDate: () -> Date
        let roundBolus: (Decimal) -> Decimal
        let simulate: (_ carbs: Decimal, _ bolus: Decimal, _ date: Date) async -> Determination?
        /// See `BolusOfferService.mealScreenRefusal`.
        let bolusRefusal: (_ units: Decimal, _ isTyped: Bool, _ determinedAt: Date?) async -> BolusOffer.Reason?
        let storeCarbs: ([CarbsEntry]) async throws -> Void
        let enactBolus: (_ amount: Double, _ report: @escaping (Bool, String) -> Void) async -> Void
        let updateLoop: () async throws -> Void
        let isGlucoseDataFresh: (Date?) -> Bool
    }

    @Observable final class StateModel: BaseStateModel<Provider> {
        @ObservationIgnored @Injected() var unlockmanager: UnlockManager!
        @ObservationIgnored @Injected() var apsManager: APSManager!
        @ObservationIgnored @Injected() var broadcaster: Broadcaster!
        @ObservationIgnored @Injected() var pumpHistoryStorage: PumpHistoryStorage!
        @ObservationIgnored @Injected() var settings: SettingsManager!
        @ObservationIgnored @Injected() var nsManager: NightscoutManager!
        @ObservationIgnored @Injected() var carbsStorage: CarbsStorage!
        @ObservationIgnored @Injected() var glucoseStorage: GlucoseStorage!
        @ObservationIgnored @Injected() var determinationStorage: DeterminationStorage!
        @ObservationIgnored @Injected() var bolusCalculationManager: BolusCalculationManager!
        @ObservationIgnored @Injected() var bolusOfferService: BolusOfferService!

        @ObservationIgnored lazy var services: MealServices = {
            let apsManager = self.apsManager!
            let bolusOfferService = self.bolusOfferService!
            let carbsStorage = self.carbsStorage!
            let glucoseStorage = self.glucoseStorage!
            return MealServices(
                lastLoopDate: { apsManager.lastLoopDate },
                roundBolus: { apsManager.roundBolus(amount: $0) },
                simulate: { carbs, bolus, date in
                    await apsManager.simulateDetermineBasal(
                        simulatedCarbsAmount: carbs,
                        simulatedBolusAmount: bolus,
                        simulatedCarbsDate: date
                    )
                },
                bolusRefusal: { units, isTyped, determinedAt in
                    await bolusOfferService.mealScreenRefusal(units, isTyped: isTyped, determinedAt: determinedAt)
                },
                storeCarbs: { try await carbsStorage.storeCarbs($0, areFetchedFromRemote: false) },
                enactBolus: { amount, report in
                    await apsManager.enactBolus(amount: amount, isSMB: false, callback: report)
                },
                updateLoop: { try await apsManager.determineBasalSync() },
                isGlucoseDataFresh: { glucoseStorage.isGlucoseDataFresh($0) }
            )
        }()

        var lowGlucose: Decimal = 70
        var highGlucose: Decimal = 180
        var glucoseColorScheme: GlucoseColorScheme = .staticColor

        var predictions: Predictions?
        var amount: Decimal = 0
        var insulinRecommended: Decimal = 0
        var insulinRequired: Decimal = 0
        var units: GlucoseUnits = .mgdL
        var threshold: Decimal = 0
        var maxBolus: Decimal = 0
        var maxExternal: Decimal { maxBolus * 3 }
        var maxIOB: Decimal = 0
        var maxCOB: Decimal = 0
        var errorString: Decimal = 0
        var evBG: Decimal = 0
        var isf: Decimal = 0
        var error: Bool = false
        var minGuardBG: Decimal = 0
        var minDelta: Decimal = 0
        var expectedDelta: Decimal = 0
        var minPredBG: Decimal = 0
        var lastLoopDate: Date?
        var isAwaitingDeterminationResult: Bool = false
        var carbRatio: Decimal = 0

        var addButtonPressed: Bool = false

        var target: Decimal = 0
        var cob: Int16 = 0
        var iob: Decimal = 0

        var currentBG: Decimal = 0
        var fifteenMinInsulin: Decimal = 0
        var deltaBG: Decimal = 0
        var targetDifferenceInsulin: Decimal = 0
        var targetDifference: Decimal = 0
        var wholeCob: Decimal = 0
        var wholeCobInsulin: Decimal = 0
        var iobInsulinReduction: Decimal = 0
        var wholeCalc: Decimal = 0
        var factoredInsulin: Decimal = 0
        var insulinCalculated: Decimal = 0
        var dosingMode: DosingMode = .open

        /// What oref says is still needed on top of scheduled basal, discounted by the user's
        /// Recommended Bolus Percentage and capped at Max Bolus. Never `smbToDeliver`, which oref
        /// pairs with a compensating low temp that is not enacted here.
        var algorithmSuggestedBolus: Decimal {
            guard insulinRequired > 0 else { return 0 }
            return min(insulinRequired * fraction, maxBolus)
        }

        var fraction: Decimal = 0
        var basal: Decimal = 0
        var fattyMeals: Bool = false
        var fattyMealFactor: Decimal = 0
        var useFattyMealCorrectionFactor: Bool = false {
            didSet { if useFattyMealCorrectionFactor != oldValue { entryChanged() } }
        }

        var displayPresets: Bool = true
        var confirmBolus: Bool = false

        var currentBasal: Decimal = 0
        var currentCarbRatio: Decimal = 0
        var currentBGTarget: Decimal = 0
        var currentISF: Decimal = 0

        var sweetMeals: Bool = false
        var sweetMealFactor: Decimal = 0
        var useSuperBolus: Bool = false {
            didSet { if useSuperBolus != oldValue { entryChanged() } }
        }

        var superBolusInsulin: Decimal = 0

        var meal: [CarbsEntry]?
        var carbs: Decimal = 0 {
            didSet { if carbs != oldValue { entryChanged() } }
        }

        var fat: Decimal = 0
        var protein: Decimal = 0
        var note: String = ""

        var date = Date() {
            didSet { if date != oldValue { entryChanged() } }
        }

        let defaultDate = Date()

        var carbsRequired: Decimal?
        var useFPUconversion: Bool = false
        var dish: String = ""
        var selection: MealPresetStored?
        var summation: [String] = []
        var maxCarbs: Decimal = 0
        var maxFat: Decimal = 0
        var maxProtein: Decimal = 0

        var id_: String = ""
        var summary: String = ""

        var externalInsulin: Bool = false {
            didSet {
                guard externalInsulin != oldValue else { return }
                ageNotice = nil
                // A dose from Beta was meant for the pump, or copied for external insulin. It must not become the other.
                if !userEditedBolus { amount = 0 }
                entryChanged()
            }
        }

        var showInfo: Bool = false
        var glucoseFromPersistence: [GlucoseStored] = []
        /// Most recent reading. This model fetches glucose sorted `ascending: false`, so the
        /// latest is `.first` — use this accessor instead of `.first`/`.last` at call sites,
        /// since Home.StateModel sorts the opposite way under the same property name.
        var latestGlucose: GlucoseStored? { glucoseFromPersistence.first }
        var latestGlucoseDate: Date?
        var determination: [OrefDetermination] = []
        var preprocessedData: [(id: UUID, forecast: Forecast, forecastValue: ForecastValue)] = []
        var predictionsForChart: Predictions?
        var simulatedDetermination: Determination?

        var minForecast: [Int] = []
        var maxForecast: [Int] = []
        @MainActor var minCount: Int = 12 // count of Forecasts drawn in 5 min distances, i.e. 12 means a min of 1 hour
        var forecastDisplayType: ForecastDisplayType = .cone
        var isSmoothingEnabled: Bool = false
        var stops: [Gradient.Stop] = []

        let now = Date.now

        // MARK: - Filled-in bolus

        /// True once the user has put their own amount in the bolus field. Beta then leaves it alone until the screen
        /// is closed.
        var userEditedBolus = false

        /// False from the moment anything the dose depends on changes until the dose for it has been worked out.
        var isDoseReady = false

        /// True from an accepted tap on the button. Until it ends, further taps do nothing and the bolus on screen
        /// stays as it was tapped.
        private(set) var isSubmitting = false

        /// Set while Beta's figures are too old to fill in a bolus.
        private var ageNotice: QuickMeal.Notice?
        /// Why the last tap saved nothing. Stays until the entry changes or the next tap.
        private var tapNotice: QuickMeal.Notice?
        var notice: QuickMeal.Notice? { tapNotice ?? ageNotice }

        /// The bolus field shows Beta's calculated bolus rather than the user's own amount.
        var isFollowingBolus: Bool { !userEditedBolus && !externalInsulin }

        /// The filled-in dose belongs to an older entry, glucose or loop result, so it must not be given.
        var isWaitingForDose: Bool { isFollowingBolus && !isDoseReady }

        let viewContext = CoreDataStack.shared.persistentContainer.viewContext

        var isActive: Bool = false

        var showDeterminationFailureAlert = false
        var determinationFailureMessage = ""

        // MARK: - NSFetchedResultsControllers

        //
        // Glucose, the latest determination and the last pump bolus are driven by
        // NSFetchedResultsControllers bound to the viewContext. They keep their `fetchedObjects`
        // continuously in sync and notify us through their delegate's `onContentChange` closure.

        @ObservationIgnored let glucoseControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var glucoseController: NSFetchedResultsController<GlucoseStored> = {
            let request = NSFetchRequest<GlucoseStored>(entityName: "GlucoseStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \GlucoseStored.date, ascending: false)]
            request.predicate = NSPredicate.glucose
            request.fetchBatchSize = 50
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = glucoseControllerDelegate
            return controller
        }()

        @ObservationIgnored let determinationControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var determinationController: NSFetchedResultsController<OrefDetermination> = {
            let request = NSFetchRequest<OrefDetermination>(entityName: "OrefDetermination")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OrefDetermination.deliverAt, ascending: false)]
            request.predicate = NSPredicate.predicateFor30MinAgoForDetermination
            request.fetchLimit = 1
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = determinationControllerDelegate
            return controller
        }()

        @ObservationIgnored let lastBolusControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var lastBolusController: NSFetchedResultsController<PumpEventStored> = {
            let request = NSFetchRequest<PumpEventStored>(entityName: "PumpEventStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \PumpEventStored.timestamp, ascending: false)]
            request.predicate = NSPredicate.lastPumpBolus
            request.fetchLimit = 1
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = lastBolusControllerDelegate
            return controller
        }()

        private var subscriptions = Set<AnyCancellable>()

        typealias PumpEvent = PumpEventStored.EventType

        var bolusProgress: Decimal?
        var bolusStatus: BolusStatus = .noBolus
        var lastPumpBolus: PumpEventStored?

        func unsubscribe() {
            subscriptions.forEach { $0.cancel() }
            subscriptions.removeAll()
        }

        override func subscribe() {
            guard isActive else {
                return
            }

            debug(.bolusState, "subscribe fired")
            setupBolusStateConcurrently()
            subscribeToBolusProgress()
        }

        deinit {
            debug(.bolusState, "StateModel deinit called")
        }

        private var hasCleanedUp = false

        /// In-flight work started by this instance; cancelled in `cleanupTreatmentState()`.
        @ObservationIgnored private var setupTask: Task<Void, Never>?
        @ObservationIgnored private var doseUpdateTask: Task<Void, Never>?

        func cleanupTreatmentState() {
            guard !hasCleanedUp else { return }
            hasCleanedUp = true

            unsubscribe()
            lifetime = Lifetime()

            // Stop the FRC → recompute pipelines; a dismissed instance must not keep
            // re-running the bolus calculator on every viewContext merge.
            glucoseControllerDelegate.onContentChange = nil
            determinationControllerDelegate.onContentChange = nil
            lastBolusControllerDelegate.onContentChange = nil

            // Cancel in-flight work — the setup task awaits a full oref simulation.
            setupTask?.cancel()
            doseUpdateTask?.cancel()

            broadcaster?.unregister(DeterminationObserver.self, observer: self)
            broadcaster?.unregister(BolusFailureObserver.self, observer: self)

            debug(.bolusState, "StateModel cleanup() finished")
        }

        private func setupBolusStateConcurrently() {
            debug(.bolusState, "Setting up bolus state concurrently...")
            setupTask = Task {
                // Load settings and observers first so the determination controller's initial
                // population (which runs calculateInsulin) sees correct values.
                do {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask {
                            await self.getAllSettingsValues()
                        }
                        group.addTask {
                            await self.setupSettings()
                        }
                        group.addTask {
                            self.registerObservers()
                        }

                        // Wait for all tasks to complete
                        try await group.waitForAll()
                    }
                } catch let error as NSError {
                    debug(.default, "Failed to setup bolus state concurrently: \(error)")
                }

                // viewContext-bound FRCs: guard and wiring share one main-actor slice.
                await MainActor.run {
                    guard !Task.isCancelled, !self.hasCleanedUp else { return }
                    self.setupGlucoseController()
                    self.setupDeterminationController()
                    self.setupLastBolusController()
                    self.recalculateDose()
                }
            }
        }

        /// Mirrors `apsManager.bolusProgress` (a `CurrentValueSubject<Decimal?, Never>`) directly into the
        /// state model so the View can read both the progress fraction (0.0–1.0) and a derived in-progress
        /// flag. Stored in `lifetime` to match the Home module's pattern (HomeStateModel.registerObservers).
        private func subscribeToBolusProgress() {
            apsManager.bolusProgress
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusProgress, on: self)
                .store(in: &lifetime)

            // The loop reports its figures before it counts as finished, so the first dose after a gap needs another look.
            apsManager.lastLoopDateSubject
                .receive(on: DispatchQueue.main)
                .sink { [weak self] loopDate in
                    guard let self else { return }
                    self.lastLoopDate = loopDate
                    guard self.ageNotice == .oldLoop else { return }
                    self.recalculateDose()
                }
                .store(in: &lifetime)

            provider.deviceManager.bolusTrigger
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusStatus, on: self)
                .store(in: &lifetime)
        }

        func cancelBolus() {
            Task {
                await apsManager.cancelBolus(nil)
                try? await apsManager.determineBasalSync()
            }
        }

        // MARK: - Basal

        private enum SettingType {
            case basal
            case carbRatio
            case bgTarget
            case isf
        }

        func getAllSettingsValues() async {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await self.getCurrentSettingValue(for: .basal)
                }
                group.addTask {
                    await self.getCurrentSettingValue(for: .carbRatio)
                }
                group.addTask {
                    await self.getCurrentSettingValue(for: .bgTarget)
                }
                group.addTask {
                    await self.getCurrentSettingValue(for: .isf)
                }
                group.addTask {
                    let getMaxBolus = await self.provider.getPumpSettings().maxBolus
                    await MainActor.run {
                        self.maxBolus = getMaxBolus
                    }
                }
                group.addTask {
                    let getPreferences = await self.provider.getPreferences()
                    await MainActor.run {
                        self.maxIOB = getPreferences.maxIOB
                        self.maxCOB = getPreferences.maxCOB
                    }
                }
            }
        }

        private func registerObservers() {
            broadcaster.register(DeterminationObserver.self, observer: self)
            broadcaster.register(BolusFailureObserver.self, observer: self)
        }

        @MainActor private func setupSettings() async {
            units = settingsManager.settings.units
            fraction = settings.settings.overrideFactor
            dosingMode = settings.settings.dosingMode
            fattyMeals = settings.settings.fattyMeals
            fattyMealFactor = settings.settings.fattyMealFactor
            sweetMeals = settings.settings.sweetMeals
            sweetMealFactor = settings.settings.sweetMealFactor
            displayPresets = settings.settings.displayPresets
            confirmBolus = settings.settings.confirmBolus
            forecastDisplayType = settings.settings.forecastDisplayType
            lowGlucose = settingsManager.settings.low
            highGlucose = settingsManager.settings.high
            maxCarbs = settings.settings.maxCarbs
            maxFat = settings.settings.maxFat
            maxProtein = settings.settings.maxProtein
            useFPUconversion = settingsManager.settings.useFPUconversion
            isSmoothingEnabled = settingsManager.settings.smoothGlucose
            glucoseColorScheme = settingsManager.settings.glucoseColorScheme
        }

        private func getCurrentSettingValue(for type: SettingType) async {
            let now = Date()
            let calendar = Calendar.current
            let entries: [(start: String, value: Decimal)]

            switch type {
            case .basal:
                let basalEntries = await provider.getBasalProfile()
                entries = basalEntries.map { ($0.start, $0.rate) }
            case .carbRatio:
                let carbRatios = await provider.getCarbRatios()
                entries = carbRatios.schedule.map { ($0.start, $0.ratio) }
            case .bgTarget:
                let bgTargets = await provider.getBGTargets()
                entries = bgTargets.targets.map { ($0.start, $0.low) }
            case .isf:
                let isfValues = await provider.getISFValues()
                entries = isfValues.sensitivities.map { ($0.start, $0.sensitivity) }
            }

            for (index, entry) in entries.enumerated() {
                guard let entryTime = TherapySettingsUtil.parseTime(entry.start) else {
                    debug(.default, "Invalid entry start time: \(entry.start)")
                    continue
                }

                let entryComponents = calendar.dateComponents([.hour, .minute, .second], from: entryTime)
                let entryStartTime = calendar.date(
                    bySettingHour: entryComponents.hour!,
                    minute: entryComponents.minute!,
                    second: entryComponents.second ?? 0, // Set seconds to 0 if not provided
                    of: now
                )!

                let entryEndTime: Date
                if index < entries.count - 1 {
                    if let nextEntryTime = TherapySettingsUtil.parseTime(entries[index + 1].start) {
                        let nextEntryComponents = calendar.dateComponents([.hour, .minute, .second], from: nextEntryTime)
                        entryEndTime = calendar.date(
                            bySettingHour: nextEntryComponents.hour!,
                            minute: nextEntryComponents.minute!,
                            second: nextEntryComponents.second ?? 0,
                            of: now
                        )!
                    } else {
                        entryEndTime = calendar.date(byAdding: .day, value: 1, to: entryStartTime)!
                    }
                } else {
                    entryEndTime = calendar.date(byAdding: .day, value: 1, to: entryStartTime)!
                }

                if now >= entryStartTime, now < entryEndTime {
                    await MainActor.run {
                        switch type {
                        case .basal:
                            currentBasal = entry.value
                        case .carbRatio:
                            currentCarbRatio = entry.value
                        case .bgTarget:
                            currentBGTarget = entry.value
                        case .isf:
                            currentISF = entry.value
                        }
                    }
                    return
                }
            }
        }

        // MARK: CALCULATIONS FOR THE BOLUS CALCULATOR

        /// Calculate insulin recommendation
        /// - Parameter forecast: the simulation of what is on screen, or nil if it failed. The calculator then uses the
        ///   last loop's figures.
        @MainActor private func calculateInsulin(using forecast: Determination?) async -> Decimal {
            let forecastMinPredBG = forecast.map { $0.minPredBGFromReason ?? 0 }

            var simulatedCOB: Int16?
            if let simulatedCobValue = forecast?.cob {
                // Convert Decimal to Int16 and cap at maxCOB
                let cobInt16 = Int16(truncating: NSDecimalNumber(decimal: simulatedCobValue))
                let maxCobInt16 = Int16(truncating: NSDecimalNumber(decimal: maxCOB))
                simulatedCOB = min(maxCobInt16, cobInt16)
            }

            // Check if this is a backdated entry by comparing with the default date using a tolerance
            let isBackdated = abs(date.timeIntervalSince(defaultDate)) > 1.0

            let result = await bolusCalculationManager.handleBolusCalculation(
                carbs: carbs,
                useFattyMealCorrection: useFattyMealCorrectionFactor,
                useSuperBolus: useSuperBolus,
                lastLoopDate: services.lastLoopDate(),
                minPredBG: forecastMinPredBG,
                simulatedCOB: simulatedCOB,
                isBackdated: isBackdated
            )

            // Without the stray digits of the pump's rounding, the dose is exactly what the bolus field shows.
            let dose = BolusOffer.cleaned(services.roundBolus(result.insulinCalculated))

            // A superseded run must not overwrite the breakdown a newer run published.
            guard !Task.isCancelled else { return dose }

            // Update state properties with calculation results on main thread
            await MainActor.run {
                targetDifference = result.targetDifference
                targetDifferenceInsulin = result.targetDifferenceInsulin
                wholeCob = result.wholeCob
                wholeCobInsulin = result.wholeCobInsulin
                iobInsulinReduction = result.iobInsulinReduction
                superBolusInsulin = result.superBolusInsulin
                wholeCalc = result.wholeCalc
                factoredInsulin = result.factoredInsulin
                fifteenMinInsulin = result.fifteenMinutesInsulin
            }

            return dose
        }

        /// The user changed something the dose depends on.
        private func entryChanged() {
            tapNotice = nil
            recalculateDose()
        }

        /// Call when anything the dose depends on has changed. Must be called on the main thread.
        /// The dose on screen can't be given until it has been worked out again.
        func recalculateDose() {
            isDoseReady = false
            doseUpdateTask?.cancel()
            doseUpdateTask = Task { @MainActor [weak self] in
                // Wait for a pause in the typing.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self, self.isActive else { return }
                await self.updateDose()
            }
        }

        /// Works out the dose for what is on screen, fills it in and redraws the forecast with it.
        /// Every change cancels this and starts it again, so an answer for an older entry is never used.
        @MainActor private func updateDose() async {
            // A filled-in dose is left out: it would lower the forecast that the next dose is worked out from.
            let forecast = await services.simulate(carbs, isFollowingBolus ? 0 : amount, date)
            guard !Task.isCancelled else { return }

            let dose = await calculateInsulin(using: forecast)
            guard !Task.isCancelled else { return }
            insulinCalculated = dose
            fillInFollowedBolus()

            // The low glucose warning comes from this forecast, so the dose can't be given before it is there.
            if carbs == 0, amount == 0 {
                updateDeterminationFromController()
                await updateForecasts(with: mapForecastsFromController())
            } else {
                await updateForecasts()
            }
            guard !Task.isCancelled else { return }
            isDoseReady = true
        }

        /// Puts Beta's dose in the bolus field, unless the user has entered their own.
        func fillInFollowedBolus() {
            guard !externalInsulin, !isSubmitting else { return }
            ageNotice = tooOld
            if isFollowingBolus, ageNotice != nil { tapNotice = nil }
            if let followed = QuickMeal.followedBolus(
                recommended: insulinCalculated, glucoseDate: latestGlucoseDate, loopDate: services.lastLoopDate(),
                now: services.now(), userEdited: userEditedBolus
            ) {
                amount = followed
            }
        }

        private var tooOld: QuickMeal.Notice? {
            QuickMeal.tooOld(glucoseDate: latestGlucoseDate, loopDate: services.lastLoopDate(), now: services.now())
        }

        /// The user is typing in the bolus field or clearing it, even if the amount stays the same.
        func userTypedBolus() {
            guard !isSubmitting else { return }
            userEditedBolus = true
            tapNotice = nil
        }

        /// The bolus field also reports the doses Beta fills in, a moment later. Those are ignored.
        func bolusFieldChanged(to newAmount: Decimal) {
            guard userEditedBolus, !isSubmitting else { return }
            amount = newAmount
        }

        /// The recommendation button: the field follows Beta's dose again. For external insulin it only copies the amount.
        func useRecommendation() {
            guard isDoseReady, !isSubmitting else { return }
            ageNotice = tooOld
            guard ageNotice == nil else { return }

            // Not the user's own amount, even when copied for external insulin: unticking External then clears it.
            userEditedBolus = false
            if externalInsulin {
                amount = insulinCalculated
            } else {
                fillInFollowedBolus()
                // This recommendation was worked out with the typed dose in the forecast.
                recalculateDose()
            }
        }

        // MARK: - Button tasks

        /// Whether the bolus the user saw when tapping may be given. If not, the screen says why.
        func mayUseBolus(shown: Decimal) -> Bool {
            if isFollowingBolus, shown > 0 {
                if let tooOld {
                    amount = 0
                    ageNotice = tooOld
                    tapNotice = nil
                    recalculateDose()
                    return false
                }
                // While Face ID is up the field keeps the dose shown, but the calculation moves on behind it.
                guard shown == insulinCalculated else {
                    tapNotice = .doseChanged
                    return false
                }
            }
            guard !isWaitingForDose, shown == amount else {
                tapNotice = .doseChanged
                return false
            }
            return true
        }

        /// Saves the meal and gives the bolus. Must be called on the main thread.
        /// - Parameter shownBolus: the bolus the user saw when tapping. It is exactly what is given.
        func invokeTreatmentsTask(shownBolus: Decimal) {
            guard !isSubmitting, mayUseBolus(shown: shownBolus) else { return }
            isSubmitting = true
            tapNotice = nil

            Task { @MainActor in
                debug(.bolusState, "invokeTreatmentsTask fired")

                if shownBolus > 0 {
                    guard await unlock(), isActive, await passesLastCheck(shownBolus) else {
                        isSubmitting = false
                        fillInFollowedBolus()
                        recalculateDose()
                        return
                    }
                }
                await save(bolus: shownBolus)
            }
        }

        /// Asks Face ID. If it is refused, the entry stays on screen with a line saying that nothing was saved.
        @MainActor private func unlock() async -> Bool {
            do {
                if try await unlockmanager.unlock() { return true }
                tapNotice = .notUnlocked(String(localized: "Authentication failed. Please try again."))
            } catch {
                debug(.bolusState, "Authentication error for bolus: \(error)")
                tapNotice = .notUnlocked(parseAuthenticationError(from: error))
            }
            return false
        }

        /// The last check before anything is saved. Face ID can take a while, and much may have changed.
        @MainActor private func passesLastCheck(_ shownBolus: Decimal) async -> Bool {
            if !externalInsulin {
                let isTyped = userEditedBolus
                // The loop result on screen, which the dose was worked out from.
                let determinedAt = determination.first?.deliverAt
                if let reason = await services.bolusRefusal(shownBolus, isTyped, determinedAt) {
                    tapNotice = .refused(reason)
                    return false
                }
            }
            // Nothing may be awaited from here until the meal is being saved. The screen may also have been closed.
            return isActive && mayUseBolus(shown: shownBolus)
        }

        /// Only call once every check has passed.
        @MainActor private func save(bolus: Decimal) async {
            // Without this, iOS could suspend Beta with the carbs saved and the bolus not sent, or sent late.
            var taskID: UIBackgroundTaskIdentifier = .invalid
            taskID = UIApplication.shared.beginBackgroundTask(withName: "Meal screen") {
                if taskID != .invalid {
                    UIApplication.shared.endBackgroundTask(taskID)
                    taskID = .invalid
                }
            }
            defer {
                if taskID != .invalid {
                    UIApplication.shared.endBackgroundTask(taskID)
                    taskID = .invalid
                }
            }

            let isPumpBolus = bolus > 0 && !externalInsulin
            // From here the next loop result closes the screen. A pump bolus first waits for the pump's answer.
            addButtonPressed = !isPumpBolus

            let hasMeal = carbs > 0 || fat > 0 || protein > 0
            if hasMeal {
                // Without its carbs on record the bolus must not go out: stop here and say so.
                guard await saveMeal(bolus: bolus) else { return }
            }

            if isPumpBolus {
                guard await addPumpInsulin(bolus, mealSaved: hasMeal) else { return }
            } else if bolus > 0 {
                await addExternalInsulin(bolus)
            } else {
                hideModal()
                return
            }

            // If glucose data is stale end the custom loading animation by hiding the modal
            guard services.isGlucoseDataFresh(glucoseFromPersistence.first?.date) else {
                isAwaitingDeterminationResult = false
                showDeterminationFailureAlert = true
                determinationFailureMessage = "Glucose data is stale"
                return hideModal()
            }
        }

        // MARK: - Authentication

        /// Returns a user-facing localized error message for a given authentication error.
        ///
        /// This function inspects the provided `Error` to determine whether it is an `LAError`,
        /// and maps its error code to a human-readable, localized string describing the reason
        /// for the failure. If the error is not an `LAError`, a generic fallback message is returned.
        ///
        /// - Parameter error: The `Error` returned from an authentication attempt (e.g., via `LAContext.evaluatePolicy`).
        /// - Returns: A localized `String` describing the cause of the authentication failure.
        private func parseAuthenticationError(from error: Error) -> String {
            guard let laError = error as? LAError else {
                return String(
                    localized: "An unknown authentication error occurred. Please try again."
                )
            }

            switch laError.code {
            case .authenticationFailed:
                return String(
                    localized: "Authentication failed. Please try again."
                )

            case .userCancel:
                return String(
                    localized: "Authentication was canceled by you."
                )

            case .userFallback:
                return String(
                    localized: "You tapped the fallback option, but no fallback method is configured."
                )

            case .systemCancel:
                return String(
                    localized: "Authentication was canceled by the system. Try again."
                )

            case .appCancel:
                return String(
                    localized: "Authentication was canceled by the app."
                )

            case .invalidContext:
                return String(
                    localized: "Authentication context is invalid. Please try again."
                )

            case .notInteractive:
                return String(
                    localized: "Authentication UI cannot be displayed. Try restarting the app."
                )

            case .passcodeNotSet:
                return String(
                    localized: "Authentication requires a device passcode. Please set one in iOS Settings > Face ID & Passcode."
                )

            case .biometryNotAvailable:
                return String(
                    localized: "Biometric authentication is not available on this device."
                )

            case .biometryNotEnrolled:
                return String(
                    localized: "No biometric identities are enrolled. Please set up Face ID or Touch ID."
                )

            case .biometryLockout,
                 .touchIDLockout:
                return String(
                    localized: "Biometric authentication is locked due to multiple failed attempts. Please unlock your device using your passcode."
                )

            case .biometryDisconnected,
                 .biometryNotPaired:
                return String(
                    localized: "Biometric accessory is missing or not connected. Please reconnect it and try again."
                )

            default:
                return String(
                    localized: "An unknown biometric authentication error occurred. Please try again."
                )
            }
        }

        // MARK: - Insulin

        /// Returns false when the pump did not confirm the bolus; the alert then says what was saved.
        @MainActor private func addPumpInsulin(_ units: Decimal, mealSaved: Bool) async -> Bool {
            // show loading animation
            isAwaitingDeterminationResult = true

            var result = BolusResult.unknown
            await services.enactBolus(Double(min(units, maxBolus))) { success, message in
                result = BolusResult(enacted: success, message: message)
                // The pump answers before the loop updates, and that update then closes the screen.
                if success { DispatchQueue.main.async { self.addButtonPressed = true } }
            }

            guard let failure = QuickMeal.pumpFailureText(result, mealSaved: mealSaved) else { return true }
            isAwaitingDeterminationResult = false
            showDeterminationFailureAlert = true
            determinationFailureMessage = failure
            return false
        }

        // MARK: - EXTERNAL INSULIN

        private func addExternalInsulin(_ units: Decimal) async {
            // show loading animation
            await MainActor.run {
                self.isAwaitingDeterminationResult = true
            }
            // store external dose to pump history
            await pumpHistoryStorage.storeExternalInsulinEvent(amount: min(units, maxExternal), timestamp: date)

            do {
                // perform determine basal sync
                try await apsManager.determineBasalSync()
            } catch {
                debug(.bolusState, "External insulin stored, but updating the loop failed: \(error)")
                await MainActor.run {
                    self.isAwaitingDeterminationResult = false
                    self.showDeterminationFailureAlert = true
                    self.determinationFailureMessage = String(
                        localized: "The loop could not be updated. Check that your insulin is in History before entering it again."
                    )
                }
            }
        }

        // MARK: - Carbs

        /// Returns false when the meal could not be saved; the alert then says that nothing was logged.
        private func saveMeal(bolus: Decimal) async -> Bool {
            guard carbs > 0 || fat > 0 || protein > 0 else { return true }

            do {
                await MainActor.run {
                    self.carbs = min(self.carbs, self.maxCarbs)
                    self.fat = min(self.fat, self.maxFat)
                    self.protein = min(self.protein, self.maxProtein)
                    self.id_ = UUID().uuidString
                }

                let carbsToStore = [CarbsEntry(
                    id: id_,
                    createdAt: now,
                    actualDate: date,
                    carbs: carbs,
                    fat: fat,
                    protein: protein,
                    note: note,
                    enteredBy: CarbsEntry.local,
                    isFPU: false,
                    fpuID: fat > 0 || protein > 0 ? UUID().uuidString : nil
                )]
                try await services.storeCarbs(carbsToStore)
            } catch {
                debug(.default, "\(DebuggingIdentifiers.failed) Failed to save carbs: \(error)")
                await MainActor.run {
                    // Otherwise the next loop result closes the sheet, and this alert with it.
                    self.addButtonPressed = false
                    self.isAwaitingDeterminationResult = false
                    self.showDeterminationFailureAlert = true
                    self.determinationFailureMessage = self.externalInsulin && bolus > 0
                        ? String(
                            localized: "The meal could not be saved. Neither the carbs nor your injected insulin were recorded. Enter both again."
                        )
                        : String(
                            localized: "The meal could not be saved. No carbs were logged and no insulin was delivered."
                        )
                }
                return false
            }

            do {
                // only perform determine basal sync if the user doesn't use the pump bolus, otherwise the enact bolus func in the APSManger does a sync
                if bolus <= 0 {
                    await MainActor.run {
                        self.isAwaitingDeterminationResult = true
                    }
                    try await services.updateLoop()
                }
            } catch {
                debug(.default, "\(DebuggingIdentifiers.failed) Carbs saved, but updating the loop failed: \(error)")
            }
            return true
        }

        // MARK: - Presets

        func deletePreset() {
            if selection != nil {
                viewContext.delete(selection!)

                do {
                    guard viewContext.hasChanges else { return }
                    try viewContext.save()
                } catch {
                    print(error.localizedDescription)
                }
                carbs = 0
                fat = 0
                protein = 0
            }
            selection = nil
        }

        func removePresetFromNewMeal() {
            let a = summation.firstIndex(where: { $0 == selection?.dish! })
            if a != nil, summation[a ?? 0] != "" {
                summation.remove(at: a!)
            }
        }

        func addPresetToNewMeal() {
            if let selection = selection, let dish = selection.dish {
                summation.append(dish)
            }
        }

        func addNewPresetToWaitersNotepad(_ dish: String) {
            summation.append(dish)
        }

        func addToSummation() {
            summation.append(selection?.dish ?? "")
        }
    }
}

extension Treatments.StateModel: DeterminationObserver, BolusFailureObserver {
    func determinationDidUpdate(_: Determination) {
        guard isActive else {
            debug(.bolusState, "skipping determinationDidUpdate; view not active")
            return
        }

        DispatchQueue.main.async {
            debug(.bolusState, "determinationDidUpdate fired")
            self.isAwaitingDeterminationResult = false
            if self.addButtonPressed {
                self.hideModal()
            }
        }
    }

    func bolusDidFail() {
        DispatchQueue.main.async {
            // A dismissed instance may still observe until dealloc — don't hide an unrelated modal.
            guard self.isActive else { return }
            debug(.bolusState, "bolusDidFail fired")
            // The screen stays open: `addPumpInsulin` shows what was saved.
            self.isAwaitingDeterminationResult = false
        }
    }
}

// MARK: - Setup Glucose, Determinations and Last Bolus

extension Treatments.StateModel {
    // MARK: - Glucose Controller

    @MainActor func setupGlucoseController() {
        glucoseControllerDelegate.onContentChange = { [weak self] in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.updateGlucoseFromController()
            }
        }

        do {
            try glucoseController.performFetch()
            updateGlucoseFromController()
        } catch {
            debug(.default, "\(DebuggingIdentifiers.failed) Failed to perform glucose fetch: \(error)")
        }
    }

    @MainActor private func updateGlucoseFromController() {
        guard let objects = glucoseController.fetchedObjects else { return }

        // Store all objects for the forecast graph
        glucoseFromPersistence = objects

        // Always use the most recent reading for current glucose
        let lastGlucose = objects.first?.glucose ?? 0

        // Filter for readings less than 20 minutes old
        let twentyMinutesAgo = Date().addingTimeInterval(-20 * 60)
        let recentObjects = objects.filter {
            guard let date = $0.date else { return false }
            return date > twentyMinutesAgo
        }

        // Calculate delta using newest and oldest readings within 20-minute window
        let delta: Decimal
        if let newestInWindow = recentObjects.first?.glucose, let oldestInWindow = recentObjects.last?.glucose {
            // Newest is at index 0, oldest is at the last index
            delta = Decimal(newestInWindow) - Decimal(oldestInWindow)
        } else {
            // Not enough data points in the window
            delta = 0
        }

        // The controller also reports changes the dose does not depend on, such as an upload being marked as done.
        let isNewForDose = latestGlucoseDate != objects.first?.date || currentBG != Decimal(lastGlucose) || deltaBG != delta

        latestGlucoseDate = objects.first?.date
        currentBG = Decimal(lastGlucose)
        deltaBG = delta

        if isNewForDose { recalculateDose() }
    }

    // MARK: - Determination Controller

    @MainActor func setupDeterminationController() {
        determinationControllerDelegate.onContentChange = { [weak self] in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.updateDeterminationFromController()
                self.recalculateDose()
            }
        }

        do {
            try determinationController.performFetch()
            updateDeterminationFromController()
        } catch {
            debug(.default, "\(DebuggingIdentifiers.failed) Failed to perform determination fetch: \(error)")
        }
    }

    @MainActor private func updateDeterminationFromController() {
        guard let objects = determinationController.fetchedObjects,
              let mostRecentDetermination = objects.first else { return }

        determination = objects

        // setup vars for bolus calculation
        insulinRequired = (mostRecentDetermination.insulinReq ?? 0) as Decimal
        evBG = (mostRecentDetermination.eventualBG ?? 0) as Decimal
        minPredBG = (mostRecentDetermination.minPredBGFromReason ?? 0) as Decimal
        lastLoopDate = apsManager.lastLoopDate as Date?
        target = (mostRecentDetermination.currentTarget ?? currentBGTarget as NSDecimalNumber) as Decimal
        isf = (mostRecentDetermination.insulinSensitivity ?? currentISF as NSDecimalNumber) as Decimal
        cob = mostRecentDetermination.cob as Int16
        iob = (mostRecentDetermination.iob ?? 0) as Decimal
        basal = (mostRecentDetermination.tempBasal ?? 0) as Decimal
        carbRatio = (mostRecentDetermination.carbRatio ?? currentCarbRatio as NSDecimalNumber) as Decimal
    }

    @MainActor private func mapForecastsFromController() -> Determination? {
        guard let determinationObject = determinationController.fetchedObjects?.first else {
            return nil
        }

        let forecastsSet = determinationObject.forecasts ?? []
        let predictions = Predictions(
            iob: forecastsSet.extractValues(for: "iob"),
            zt: forecastsSet.extractValues(for: "zt"),
            cob: forecastsSet.extractValues(for: "cob"),
            uam: forecastsSet.extractValues(for: "uam")
        )

        return Determination(
            id: UUID(),
            reason: "",
            units: 0,
            insulinReq: 0,
            sensitivityRatio: 0,
            rate: 0,
            duration: 0,
            iob: 0,
            cob: 0,
            predictions: predictions.isEmpty ? nil : predictions,
            carbsReq: 0,
            temp: nil,
            reservoir: 0,
            carbRatio: 0,
            received: false
        )
    }
}

extension Treatments.StateModel {
    @MainActor func updateForecasts(with forecastData: Determination? = nil) async {
        guard isActive else {
            return
                debug(.bolusState, "updateForecasts not fired")
        }

        debug(.bolusState, "updateForecasts fired")
        if let forecastData = forecastData {
            simulatedDetermination = forecastData
            debugPrint("\(DebuggingIdentifiers.failed) minPredBG: \(minPredBG)")
        } else {
            let simulatedCarbs = carbs
            let simulatedAmount = amount
            let simulatedDate = date
            debug(.bolusState, "simulating to get forecast data")
            let simulated = await services.simulate(simulatedCarbs, simulatedAmount, simulatedDate)

            // The low glucose warning must not come from a forecast for an older entry. A newer one is on its way.
            guard !Task.isCancelled, simulatedCarbs == carbs, simulatedAmount == amount, simulatedDate == date
            else { return }
            simulatedDetermination = simulated

            // Update evBG and minPredBG from simulated determination
            if let simDetermination = simulated {
                evBG = Decimal(simDetermination.eventualBG ?? 0)
                minPredBG = simDetermination.minPredBGFromReason ?? 0
                debugPrint("\(DebuggingIdentifiers.inProgress) minPredBG: \(minPredBG)")
            }
        }

        predictionsForChart = simulatedDetermination?.predictions

        let nonEmptyArrays = [
            predictionsForChart?.iob,
            predictionsForChart?.zt,
            predictionsForChart?.cob,
            predictionsForChart?.uam
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }

        guard !nonEmptyArrays.isEmpty else {
            minForecast = []
            maxForecast = []
            return
        }

        minCount = max(12, nonEmptyArrays.map(\.count).min() ?? 0)
        guard minCount > 0 else { return }

        async let minForecastResult = Task {
            await (0 ..< self.minCount).map { index in
                nonEmptyArrays.compactMap { $0.indices.contains(index) ? $0[index] : nil }.min() ?? 0
            }
        }.value

        async let maxForecastResult = Task {
            await (0 ..< self.minCount).map { index in
                nonEmptyArrays.compactMap { $0.indices.contains(index) ? $0[index] : nil }.max() ?? 0
            }
        }.value

        let minResult = await minForecastResult
        let maxResult = await maxForecastResult

        guard !Task.isCancelled else { return }

        minForecast = minResult
        maxForecast = maxResult
    }
}

private extension Predictions {
    var isEmpty: Bool {
        iob == nil && zt == nil && cob == nil && uam == nil
    }
}

// MARK: - Last Pump Bolus

extension Treatments.StateModel {
    /// Mirrors `HomeStateModel`'s last-bolus controller so the in-progress visualizer can show the
    /// running pump-bolus's amount as the denominator (not the user's pending entry).
    /// Filters out external boluses via `NSPredicate.lastPumpBolus`.
    @MainActor func setupLastBolusController() {
        lastBolusControllerDelegate.onContentChange = { [weak self] in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.updateLastBolusFromController()
            }
        }

        do {
            try lastBolusController.performFetch()
            updateLastBolusFromController()
        } catch {
            debug(.default, "\(DebuggingIdentifiers.failed) Failed to perform last bolus fetch: \(error)")
        }
    }

    @MainActor private func updateLastBolusFromController() {
        lastPumpBolus = lastBolusController.fetchedObjects?.first
    }
}

private extension Set where Element == Forecast {
    /// Extracts the sorted forecast values for a given prediction type (iob/zt/cob/uam).
    func extractValues(for type: String) -> [Int]? {
        let values = first { $0.type == type }?
            .forecastValuesArray
            .map { Int($0.value) }
        return (values?.isEmpty ?? true) ? nil : values
    }
}
