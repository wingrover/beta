import Foundation
import Testing
#if !TRIO_ALGORITHM_PACKAGE
    import CoreData
    import SwiftUI
    import Swinject
    import UIKit
#endif

@testable import Trio

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

@Suite("Meal screen: rules") struct QuickMealRuleTests {
    private func followed(
        _ recommended: Decimal, glucose: Date? = now, loop: Date = now, userEdited: Bool = false
    ) -> Decimal? {
        QuickMeal.followedBolus(
            recommended: recommended, glucoseDate: glucose, loopDate: loop, now: now, userEdited: userEdited
        )
    }

    @Test("Glucose counts as fresh up to 15 minutes old") func glucoseAge() {
        #expect(QuickMeal.isGlucoseFresh(now, now: now))
        #expect(QuickMeal.isGlucoseFresh(ago(15 * 60), now: now))
        #expect(!QuickMeal.isGlucoseFresh(ago(15 * 60 + 1), now: now))
        #expect(!QuickMeal.isGlucoseFresh(nil, now: now))
    }

    @Test("Glucose from the future is not fresh, beyond a minute of clock drift") func futureGlucose() {
        #expect(QuickMeal.isGlucoseFresh(ago(-60), now: now))
        #expect(!QuickMeal.isGlucoseFresh(ago(-61), now: now))
    }

    @Test("What is too old: glucose first, then the loop") func tooOld() {
        #expect(QuickMeal.tooOld(glucoseDate: now, loopDate: ago(15 * 60), now: now) == nil)
        #expect(QuickMeal.tooOld(glucoseDate: now, loopDate: ago(15 * 60 + 1), now: now) == .oldLoop)
        #expect(QuickMeal.tooOld(glucoseDate: now, loopDate: ago(-61), now: now) == .oldLoop)
        #expect(QuickMeal.tooOld(glucoseDate: nil, loopDate: .distantPast, now: now) == .oldGlucose)
    }

    @Test("The bolus follows the recommendation, never below 0") func follows() {
        #expect(followed(4.2) == 4.2)
        #expect(followed(-1) == 0)
    }

    @Test("A typed bolus is left alone") func typedBolus() {
        #expect(followed(4.2, userEdited: true) == nil)
        #expect(followed(4.2, glucose: nil, loop: .distantPast, userEdited: true) == nil)
    }

    @Test("No bolus is filled in from old figures") func oldFigures() {
        for date in [nil, ago(16 * 60), ago(-61)] { #expect(followed(4.2, glucose: date) == 0) }
        #expect(followed(4.2, loop: ago(16 * 60)) == 0)
    }

    @Test("The button says everything a tap will do") func labels() {
        let dose = Decimal(string: "4.2")!
        func label(_ carbs: Decimal, _ units: Decimal, fatOrProtein: Bool = false) -> String? {
            QuickMeal.screenLabel(carbs: carbs, units: units, hasFatOrProtein: fatOrProtein)
        }
        #expect(label(40, dose) == "Log 40 g + bolus \(dose.formatted()) U")
        #expect(label(40, 0) == "Log 40 g")
        #expect(label(0, dose) == "Bolus \(dose.formatted()) U")
        #expect(label(0, 0) == nil)
        #expect(label(40, dose, fatOrProtein: true) == "Log meal + bolus \(dose.formatted()) U")
        #expect(label(0, dose, fatOrProtein: true) == "Log meal + bolus \(dose.formatted()) U")
        #expect(label(40, 0, fatOrProtein: true) == nil)
    }

    @Test("Every refusal at the last check says that nothing was saved") func refusalTexts() {
        for reason in [BolusOffer.Reason.pumpBusy, .recentBolus, .noData, .unconfirmed, .notReady] {
            #expect(QuickMeal.Notice.refused(reason).text.hasPrefix("Nothing was saved: \(reason.text)."))
        }
        #expect(QuickMeal.Notice.notUnlocked("Canceled.").text == "Canceled. Nothing was saved.")
    }

    @Test("After a failed bolus, says what was saved, and claims no insulin only when that is certain") func pumpFailure() {
        #expect(QuickMeal.pumpFailureText(.started, mealSaved: true) == nil)

        let refused = BolusResult.notGiven(reason: "pump not ready")
        #expect(QuickMeal.pumpFailureText(refused, mealSaved: true) == "The meal was saved, but the bolus was not given.")
        #expect(QuickMeal.pumpFailureText(refused, mealSaved: false) == "The bolus was not given.")

        for mealSaved in [true, false] {
            let text = QuickMeal.pumpFailureText(.unknown, mealSaved: mealSaved) ?? ""
            #expect(text.contains("Check pump history"))
            #expect(!text.contains("not given"))
            #expect(text.contains("The meal was saved") == mealSaved)
        }
    }
}

@Suite("Meal screen: keypad") struct KeypadTests {
    /// Presses the keys in order, starting from `start`. "<" is delete.
    private func type(_ keys: String, in amount: Keypad.Amount, from start: String = "") -> String {
        keys.reduce(start) { text, character in
            let key: Keypad.Key = character == "<" ? .delete : character == "." ? .decimal : .digit(Int(String(character))!)
            return Keypad.press(key, after: text, in: amount) ?? text
        }
    }

    @Test("Grams are up to three digits, without decimals") func grams() {
        #expect(type("45", in: .grams) == "45")
        #expect(type("1234", in: .grams) == "123")
        #expect(type("4.5", in: .grams) == "45")
        #expect(type("045", in: .grams) == "45")
        #expect(type("45<<<", in: .grams) == "")
    }

    @Test("Units take a decimal point") func units() {
        #expect(type("2.05", in: .units) == "2.05")
        #expect(type(".5", in: .units) == "0.5")
        #expect(type("1..5", in: .units) == "1.5")
        #expect(type("123", in: .units) == "12")
        #expect(type("0.0255", in: .units) == "0.025")
        #expect(type("12.055", in: .units) == "12.05")
        #expect(type("2.5<", in: .units) == "2.")
    }

    @Test("Text is read as the amount it shows") func values() {
        #expect(Keypad.value(of: "") == 0)
        #expect(Keypad.value(of: "2.") == 2)
        #expect(Keypad.value(of: "0.") == 0)
        #expect(Keypad.value(of: "2.05") == Decimal(205) / 100)
        #expect(Keypad.value(of: "45") == 45)
    }

    @Test("The first key replaces Beta's bolus and adds to the user's own") func startingText() {
        #expect(Keypad.startingText(typed: nil, value: 4, isOwnEntry: false) == "")
        #expect(Keypad.startingText(typed: "4.", value: 4, isOwnEntry: false) == "")
        #expect(Keypad.startingText(typed: nil, value: 4, isOwnEntry: true) == "4")
        #expect(Keypad.startingText(typed: "4.", value: 4, isOwnEntry: true) == "4.")
        #expect(Keypad.startingText(typed: nil, value: 0, isOwnEntry: true) == "")
        // A preset changed the carbs after they were typed.
        #expect(Keypad.startingText(typed: "40", value: 55, isOwnEntry: true) == "55")
    }
}

// The screen itself needs Xcode, so LinuxTests/run.sh skips everything below.
#if !TRIO_ALGORITHM_PACKAGE

    /// Stands in for Face ID, storage, the pump and the clock, and notes what was asked of them, in order.
    @MainActor private final class FakeBeta: UnlockManager {
        var log: [String] = []
        var clock = now
        var loopDate = now
        var faceID: Result<Bool, Error> = .success(true)
        var refusal: BolusOffer.Reason?
        var carbsError: Error?
        var pumpAnswer = (success: true, message: "")
        /// Run while Face ID, or the last check, is waiting.
        var duringFaceID: () -> Void = {}
        var duringCheck: () -> Void = {}

        func unlock() async throws -> Bool {
            log.append("Face ID")
            await Task.yield()
            duringFaceID()
            return try faceID.get()
        }

        func check(isTyped: Bool) async -> BolusOffer.Reason? {
            log.append(isTyped ? "check typed" : "check")
            await Task.yield()
            duringCheck()
            return refusal
        }

        func storeCarbs() throws {
            log.append("carbs")
            if let carbsError { throw carbsError }
        }

        func bolus(_ amount: Double, report: (Bool, String) -> Void) {
            log.append("bolus \(amount)")
            report(pumpAnswer.success, pumpAnswer.message)
        }

        func connect(to state: Treatments.StateModel) {
            state.unlockmanager = self
            // Never answers, so a dose stays as the test left it.
            state.bolusCalculationManager = SlowCalculator()
            state.services = Treatments.MealServices(
                now: { MainActor.assumeIsolated { self.clock } },
                lastLoopDate: { MainActor.assumeIsolated { self.loopDate } },
                roundBolus: { $0 },
                simulate: { _, _, _ in nil },
                bolusRefusal: { _, isTyped, _ in await self.check(isTyped: isTyped) },
                storeCarbs: { _ in try await self.storeCarbs() },
                enactBolus: { amount, report in await self.bolus(amount, report: report) },
                updateLoop: {},
                isGlucoseDataFresh: { _ in true }
            )
        }
    }

    /// A calculator whose answers arrive when, and in the order, the test says.
    @MainActor private final class SlowCalculator: BolusCalculationManager {
        private(set) var carbsAsked: [Decimal] = []
        private var waiting: [Decimal: CheckedContinuation<Decimal, Never>] = [:]

        func answer(carbs: Decimal, dose: Decimal) { waiting.removeValue(forKey: carbs)?.resume(returning: dose) }

        nonisolated func calculateInsulin(input _: CalculationInput) async -> CalculationResult { result(0) }

        nonisolated func handleBolusCalculation(
            carbs: Decimal, useFattyMealCorrection _: Bool, useSuperBolus _: Bool, lastLoopDate _: Date,
            minPredBG _: Decimal?, simulatedCOB _: Int16?, isBackdated _: Bool
        ) async -> CalculationResult {
            result(await waitForAnswer(carbs))
        }

        private func waitForAnswer(_ carbs: Decimal) async -> Decimal {
            carbsAsked.append(carbs)
            return await withCheckedContinuation { waiting[carbs] = $0 }
        }

        private nonisolated func result(_ dose: Decimal) -> CalculationResult {
            CalculationResult(
                insulinCalculated: dose, factoredInsulin: dose, wholeCalc: dose, iobInsulinReduction: 0,
                superBolusInsulin: 0, targetDifference: 0, targetDifferenceInsulin: 0, fifteenMinutesInsulin: 0,
                wholeCob: 0, wholeCobInsulin: 0
            )
        }
    }

    /// Lets the screen's own tasks run until `condition` holds, for at most two seconds.
    @MainActor private func wait(until condition: () -> Bool) async throws {
        for _ in 0 ..< 200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Suite("Meal screen: following and tapping") @MainActor struct QuickMealScreenTests {
        /// A screen with 40 g entered and 4 U worked out for it and filled in.
        private func screen(glucoseDate: Date? = now) -> (Treatments.StateModel, FakeBeta) {
            let state = Treatments.StateModel()
            let beta = FakeBeta()
            beta.connect(to: state)
            state.maxBolus = 10
            state.maxCarbs = 200
            state.carbs = 40
            state.latestGlucoseDate = glucoseDate
            publish(4, on: state)
            return (state, beta)
        }

        private func publish(_ dose: Decimal, on state: Treatments.StateModel) {
            state.insulinCalculated = dose
            state.fillInFollowedBolus()
            state.isDoseReady = true
        }

        private func type(_ dose: Decimal, on state: Treatments.StateModel) {
            state.userTypedBolus()
            state.bolusFieldChanged(to: dose)
        }

        /// Taps the button and waits until Beta has given the bolus or refused.
        private func tap(_ state: Treatments.StateModel, _ beta: FakeBeta) async throws {
            state.isActive = true
            state.invokeTreatmentsTask(shownBolus: state.amount)
            try await wait { !state.isSubmitting || state.addButtonPressed || state.showDeterminationFailureAlert }
        }

        // MARK: Filling in

        @Test("Fills in the recommendation") func fillsIn() {
            let (state, _) = screen()
            #expect(state.amount == 4)
            #expect(state.notice == nil)
            #expect(state.mayUseBolus(shown: 4))
        }

        @Test("Without fresh glucose or a recent loop, fills in nothing and says so") func oldFigures() {
            for date in [nil, ago(16 * 60), ago(-61)] {
                let (state, _) = screen(glucoseDate: date)
                #expect(state.amount == 0)
                #expect(state.notice == .oldGlucose)
            }
            let (state, beta) = screen()
            beta.loopDate = ago(16 * 60)
            state.fillInFollowedBolus()
            #expect(state.amount == 0)
            #expect(state.notice == .oldLoop)
        }

        @Test("Typing stops the following") func typing() {
            let (state, _) = screen()
            type(2, on: state)
            publish(6, on: state)
            #expect(state.amount == 2)
        }

        @Test("The field repeating a dose Beta filled in is not typing") func echo() {
            let (state, _) = screen()
            state.bolusFieldChanged(to: 3)
            #expect(state.amount == 4)
            #expect(state.isFollowingBolus)
        }

        @Test("Entering 0 when the field is already 0 is a choice of no bolus") func typedZero() {
            let (state, _) = screen()
            publish(0, on: state)
            type(0, on: state)
            publish(6, on: state)
            #expect(state.amount == 0)
        }

        @Test("The recommendation button makes the field follow again") func recommendation() {
            let (state, _) = screen()
            type(2, on: state)
            state.isDoseReady = true
            state.useRecommendation()
            #expect(state.amount == 4)
            #expect(state.isFollowingBolus)
            // It was worked out with the typed dose in the forecast, so it has to be worked out again.
            #expect(state.isWaitingForDose)
        }

        @Test("The recommendation button leaves a typed dose alone when glucose is old") func recommendationOld() {
            let (state, beta) = screen()
            type(2, on: state)
            beta.clock = now.addingTimeInterval(3600)
            state.useRecommendation()
            #expect(state.amount == 2)
            #expect(state.notice == .oldGlucose)
        }

        @Test("External insulin never follows, and ticking it clears a filled-in dose only") func external() {
            let (state, _) = screen()
            state.externalInsulin = true
            #expect(state.amount == 0)
            state.fillInFollowedBolus()
            #expect(state.amount == 0)

            let (typed, _) = screen()
            type(2, on: typed)
            typed.externalInsulin = true
            #expect(typed.amount == 2)
        }

        @Test("A recommendation copied for external insulin never becomes a pump dose") func copiedForExternal() {
            let (state, _) = screen()
            state.externalInsulin = true
            state.isDoseReady = true
            state.useRecommendation()
            #expect(state.amount == 4)
            state.externalInsulin = false
            #expect(state.amount == 0)
            #expect(state.isFollowingBolus)
            #expect(state.isWaitingForDose)
        }

        @Test("A dose typed for external insulin stays when External is unticked") func typedForExternal() {
            let (state, _) = screen()
            state.externalInsulin = true
            type(2, on: state)
            state.externalInsulin = false
            #expect(state.amount == 2)
            #expect(!state.isFollowingBolus)
        }

        @Test("An older refusal does not hide that the figures are too old") func oldRefusal() {
            for isTap in [true, false] {
                let (state, beta) = screen()
                #expect(!state.mayUseBolus(shown: 3))
                #expect(state.notice == .doseChanged)
                beta.clock = now.addingTimeInterval(3600)
                if isTap { #expect(!state.mayUseBolus(shown: 4)) } else { state.fillInFollowedBolus() }
                #expect(state.notice == .oldGlucose)
            }
        }

        @Test("After any change, a tap is refused until the dose is worked out again") func waitsForDose() {
            let changes: [(Treatments.StateModel) -> Void] = [
                { $0.carbs = 20 },
                { $0.date = $0.date.addingTimeInterval(-900) },
                { $0.useFattyMealCorrectionFactor = true },
                { $0.useSuperBolus = true },
                { $0.recalculateDose() } // new glucose or a new loop result
            ]
            for change in changes {
                let (state, _) = screen()
                change(state)
                #expect(state.isWaitingForDose)
                #expect(!state.mayUseBolus(shown: 4))
            }
        }

        @Test("An old calculation can't publish after a newer one") func lateCalculation() async throws {
            let (state, _) = screen()
            let calculator = SlowCalculator()
            state.bolusCalculationManager = calculator
            state.isActive = true

            state.carbs = 60
            try await wait { calculator.carbsAsked == [60] }
            state.carbs = 20
            try await wait { calculator.carbsAsked == [60, 20] }
            calculator.answer(carbs: 20, dose: 2)
            try await wait { state.isDoseReady }
            calculator.answer(carbs: 60, dose: 6)
            try await Task.sleep(for: .milliseconds(100))

            #expect(state.insulinCalculated == 2)
            #expect(state.amount == 2)
        }

        // MARK: The tap

        @Test("Old figures at the tap clear the filled-in dose before Face ID") func oldAtTap() async throws {
            let (state, beta) = screen()
            beta.clock = now.addingTimeInterval(15 * 60 + 1)
            beta.loopDate = beta.clock
            state.invokeTreatmentsTask(shownBolus: 4)
            #expect(state.notice == .oldGlucose)

            let (second, secondBeta) = screen()
            secondBeta.loopDate = ago(16 * 60)
            second.invokeTreatmentsTask(shownBolus: 4)
            #expect(second.notice == .oldLoop)

            for (state, beta) in [(state, beta), (second, secondBeta)] {
                #expect(state.amount == 0)
                #expect(!state.isSubmitting)
                #expect(beta.log.isEmpty)
            }
        }

        @Test("A dose that changed behind the confirm dialog is refused, until the next entry change") func changedDose() {
            let (state, _) = screen()
            publish(3, on: state)
            #expect(!state.mayUseBolus(shown: 4))
            #expect(state.notice == .doseChanged)
            state.carbs = 50
            #expect(state.notice == nil)
        }

        @Test("Face ID, then the last check, then carbs, then the bolus, once") func order() async throws {
            let (state, beta) = screen()
            state.isActive = true
            state.invokeTreatmentsTask(shownBolus: 4)
            state.invokeTreatmentsTask(shownBolus: 4)
            try await wait { state.addButtonPressed }
            state.invokeTreatmentsTask(shownBolus: 4)
            try await Task.sleep(for: .milliseconds(100))
            #expect(beta.log == ["Face ID", "check", "carbs", "bolus 4.0"])
        }

        @Test("Each refusal at the last check saves nothing and says why") func lastCheck() async throws {
            for reason in [BolusOffer.Reason.pumpBusy, .recentBolus, .noData, .unconfirmed] {
                let (state, beta) = screen()
                beta.refusal = reason
                try await tap(state, beta)
                #expect(beta.log == ["Face ID", "check"])
                #expect(state.notice == .refused(reason))
                #expect(state.isActive && !state.addButtonPressed)
            }
        }

        @Test("Whatever changes during Face ID or the last check refuses the dose") func changesWhileWaiting() async throws {
            let changes: [(Treatments.StateModel, FakeBeta) -> Void] = [
                { state, _ in state.recalculateDose() },
                { state, _ in self.publish(6, on: state) },
                { _, beta in beta.clock = now.addingTimeInterval(15 * 60 + 1)
                    beta.loopDate = beta.clock },
                { _, beta in beta.loopDate = ago(16 * 60) }
            ]
            for change in changes {
                for isDuringCheck in [false, true] {
                    let (state, beta) = screen()
                    if isDuringCheck {
                        beta.duringCheck = { change(state, beta) }
                    } else {
                        beta.duringFaceID = { change(state, beta) }
                    }
                    try await tap(state, beta)
                    #expect(!beta.log.contains("carbs"))
                    #expect(!beta.log.contains { $0.hasPrefix("bolus") })
                    #expect(state.notice != nil)
                }
            }
        }

        @Test("A typed dose skips the checks on Beta's figures") func typedDose() async throws {
            let (state, beta) = screen()
            type(2, on: state)
            state.carbs = 20
            beta.clock = now.addingTimeInterval(3600)
            try await tap(state, beta)
            #expect(beta.log == ["Face ID", "check typed", "carbs", "bolus 2.0"])
        }

        @Test("A typed dose the pump can't give is stopped before the carbs") func typedDosePumpBusy() async throws {
            let (state, beta) = screen()
            type(2, on: state)
            beta.refusal = .pumpBusy
            try await tap(state, beta)
            #expect(beta.log == ["Face ID", "check typed"])
            #expect(state.amount == 2)
            #expect(state.notice == .refused(.pumpBusy))
        }

        @Test("Refused or failed Face ID saves nothing and keeps the entry") func faceIDRefused() async throws {
            for answer in [Result<Bool, Error>.success(false), .failure(CancellationError())] {
                let (state, beta) = screen()
                type(2, on: state)
                beta.faceID = answer
                try await tap(state, beta)
                #expect(beta.log == ["Face ID"])
                #expect(state.carbs == 40)
                #expect(state.amount == 2)
                #expect(!state.showDeterminationFailureAlert)
                #expect(state.notice?.text.hasSuffix("Nothing was saved.") == true)
            }
        }

        @Test("If the screen was closed during Face ID, nothing is saved") func closedDuringFaceID() async throws {
            let (state, beta) = screen()
            beta.duringFaceID = { state.isActive = false }
            try await tap(state, beta)
            #expect(beta.log == ["Face ID"])
        }

        @Test("Carbs that can't be saved stop the bolus") func carbsFail() async throws {
            let (state, beta) = screen()
            beta.carbsError = CancellationError()
            try await tap(state, beta)
            #expect(beta.log == ["Face ID", "check", "carbs"])
            #expect(state.showDeterminationFailureAlert)
        }

        @Test("If the pump fails after the carbs, the alert says they were saved") func pumpFails() async throws {
            for message in [BolusResult.refusalText, "comms lost"] {
                let (state, beta) = screen()
                beta.pumpAnswer = (false, message)
                try await tap(state, beta)
                #expect(state.showDeterminationFailureAlert)
                #expect(state.determinationFailureMessage.contains("The meal was saved"))
                // Or the next loop result would close the screen, and the alert with it.
                #expect(!state.addButtonPressed)
            }
        }
    }

    /// Draws the real screen and checks that nothing needs scrolling on an iPhone 14, with every optional row showing.
    @Suite("Meal screen: layout", .serialized) @MainActor struct MealScreenLayoutTests {
        @Test("Everything fits above the keypad", arguments: ["meal", "full", "old"]) func fits(kind: String) async throws {
            let stack = try await CoreDataStack.createForTests()
            let context = stack.persistentContainer.viewContext
            let date = kind == "old" ? Date().addingTimeInterval(-22 * 60) : Date()
            let glucose = GlucoseStored(context: context)
            glucose.glucose = 140
            glucose.date = date
            glucose.direction = "FortyFiveUp"
            let determination = OrefDetermination(context: context)
            defer { withExtendedLifetime(stack) {} }

            let state = Treatments.StateModel()
            // Keeps the screen from connecting itself to the app's own storage and pump.
            state.isInitial = false
            state.units = .mmolL
            state.maxBolus = 10
            state.maxCarbs = 200
            state.currentBG = 140
            state.minPredBG = 100
            state.iob = 1.2
            state.cob = 20
            state.lastLoopDate = date
            state.glucoseFromPersistence = [glucose]
            state.determination = [determination]
            state.useFPUconversion = true
            state.carbs = 40
            state.insulinCalculated = 4
            state.amount = 4
            state.latestGlucoseDate = date
            let beta = FakeBeta()
            beta.clock = Date()
            beta.loopDate = Date()
            beta.connect(to: state)
            state.fillInFollowedBolus()
            // Old glucose must leave the bolus empty, with a line saying why.
            #expect(state.amount == (kind == "old" ? 0 : 4))
            #expect((state.notice == .oldGlucose) == (kind == "old"))
            if kind == "full" {
                state.fattyMeals = true
                state.sweetMeals = true
                state.minPredBG = 50
                state.userEditedBolus = true
                state.amount = 3
            }
            state.isDoseReady = true

            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            let host = UIHostingController(rootView: NavigationStack {
                Treatments.RootView(resolver: Container(), state: state)
            }.environment(AppState()))
            window.rootViewController = host
            window.isHidden = false
            // An iPhone 14 is 390 wide with 763 points between its safe areas, and the sheet's top edge takes about 20.
            // The simulator's phone may be bigger.
            let usable = window.bounds.height - window.safeAreaInsets.top - window.safeAreaInsets.bottom
            host.additionalSafeAreaInsets.bottom = max(0, usable - 743)
            host.additionalSafeAreaInsets.left = max(0, window.bounds.width - 390)
            defer { window.isHidden = true }
            try await Task.sleep(for: .seconds(1))
            window.layoutIfNeeded()

            let picture = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            // The unit test workflow keeps these pictures.
            let folder = URL(fileURLWithPath: "/tmp/trio-screens")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? picture.write(to: folder.appendingPathComponent("meal-screen-\(kind).png"))

            let list = try #require(first(UICollectionView.self, in: window))
            let room = list.bounds.height - list.adjustedContentInset.top - list.adjustedContentInset.bottom
            #expect(list.contentSize.height > 100)
            #expect(list.contentSize.height <= room, "\(list.contentSize.height) points of rows in \(room)")

            // The rows must also be in the open, not under the title bar or the keypad.
            let titleBar = try #require(first(UINavigationBar.self, in: window))
            let rows = list.visibleCells.map { $0.convert($0.bounds, to: window) }
            let top = try #require(rows.map(\.minY).min())
            let bottom = try #require(rows.map(\.maxY).max())
            let titleBottom = titleBar.convert(titleBar.bounds, to: window).maxY
            #expect(rows.count >= 6)
            #expect(top >= titleBottom, "The first row starts at \(top), under the title bar that ends at \(titleBottom)")
            #expect(bottom <= list.convert(list.bounds, to: window).maxY)
        }

        private func first<V: UIView>(_: V.Type, in view: UIView) -> V? {
            if let match = view as? V { return match }
            return view.subviews.lazy.compactMap { first(V.self, in: $0) }.first
        }
    }
#endif
