import Foundation
import Testing

@testable import Trio

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

@Suite("Meal screen: rules") struct QuickMealRuleTests {
    @Test("Glucose counts as fresh up to 15 minutes old") func glucoseAge() {
        #expect(QuickMeal.isGlucoseFresh(now, now: now))
        #expect(QuickMeal.isGlucoseFresh(ago(15 * 60), now: now))
        #expect(!QuickMeal.isGlucoseFresh(ago(15 * 60 + 1), now: now))
    }

    @Test("Missing glucose is not fresh") func missingGlucose() {
        #expect(!QuickMeal.isGlucoseFresh(nil, now: now))
    }

    @Test("Glucose from the future is not fresh, beyond a minute of clock drift") func futureGlucose() {
        #expect(QuickMeal.isGlucoseFresh(ago(-60), now: now))
        #expect(!QuickMeal.isGlucoseFresh(ago(-61), now: now))
    }

    @Test("The bolus follows the recommendation") func follows() {
        #expect(QuickMeal.followedBolus(recommended: 4.2, glucoseDate: ago(60), now: now, userEdited: false) == 4.2)
    }

    @Test("A typed bolus is left alone") func typedBolus() {
        #expect(QuickMeal.followedBolus(recommended: 4.2, glucoseDate: ago(60), now: now, userEdited: true) == nil)
        #expect(QuickMeal.followedBolus(recommended: 4.2, glucoseDate: nil, now: now, userEdited: true) == nil)
    }

    @Test("No bolus is filled in without fresh glucose") func noFreshGlucose() {
        for date in [nil, ago(16 * 60), ago(-61)] {
            #expect(QuickMeal.followedBolus(recommended: 4.2, glucoseDate: date, now: now, userEdited: false) == 0)
        }
    }

    @Test("A negative recommendation is no bolus") func negative() {
        #expect(QuickMeal.followedBolus(recommended: -1, glucoseDate: ago(60), now: now, userEdited: false) == 0)
    }

    @Test("The button says everything a tap will do") func labels() {
        let dose = Decimal(string: "4.2")!
        #expect(QuickMeal.screenLabel(carbs: 40, units: dose) == "Log 40 g + bolus \(dose.formatted()) U")
        #expect(QuickMeal.screenLabel(carbs: 40, units: 0) == "Log 40 g")
        #expect(QuickMeal.screenLabel(carbs: 0, units: dose) == "Bolus \(dose.formatted()) U")
        #expect(QuickMeal.screenLabel(carbs: 0, units: 0) == nil)
    }
}

// The screen itself needs Xcode, so LinuxTests/run.sh skips everything below.
#if !TRIO_ALGORITHM_PACKAGE

    /// Answers Face ID only when told to, and counts how often it was asked.
    @MainActor private final class FaceIDStub: UnlockManager {
        private(set) var timesAsked = 0
        private var waiting: CheckedContinuation<Bool, Never>?

        func unlock() async throws -> Bool {
            timesAsked += 1
            return await withCheckedContinuation { waiting = $0 }
        }

        func answer(_ accepted: Bool) {
            waiting?.resume(returning: accepted)
            waiting = nil
        }
    }

    /// Lets the screen's own tasks run until `condition` holds, for at most a second.
    @MainActor private func wait(until condition: () -> Bool) async throws {
        for _ in 0 ..< 100 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    /// None of these tests connects storage or a pump: a save or a dose would crash the test.
    @Suite("Meal screen: following and tapping") @MainActor struct QuickMealScreenTests {
        /// A screen with 40 g entered and 4 U worked out for it and filled in.
        private func screen(glucoseDate: Date? = ago(60)) -> Treatments.StateModel {
            let state = Treatments.StateModel()
            state.carbs = 40
            state.latestGlucoseDate = glucoseDate
            state.insulinCalculated = 4
            state.fillInFollowedBolus(now: now)
            state.isDoseReady = true
            return state
        }

        @Test("Fills in the recommendation") func fillsIn() {
            let state = screen()
            #expect(state.amount == 4)
            #expect(state.bolusNotice == nil)
            #expect(state.mayUseBolus(shown: 4, now: now))
        }

        @Test("Without fresh glucose, fills in nothing and says so") func staleGlucose() {
            for date in [nil, ago(16 * 60), ago(-61)] {
                let state = screen(glucoseDate: date)
                #expect(state.amount == 0)
                #expect(state.bolusNotice == .oldGlucose)
            }
        }

        @Test("Typing stops the following") func typing() {
            let state = screen()
            state.bolusFieldChanged(to: 2, isOtherFieldFocused: false)
            state.insulinCalculated = 6
            state.fillInFollowedBolus(now: now)
            #expect(state.amount == 2)
        }

        @Test("The field repeating a filled-in dose is not typing") func echo() {
            let state = screen()
            state.bolusFieldChanged(to: 4, isOtherFieldFocused: false)
            #expect(!state.userEditedBolus)
        }

        @Test("A late repeat of an older dose, while typing carbs, is ignored") func lateEcho() {
            let state = screen()
            state.bolusFieldChanged(to: 3, isOtherFieldFocused: true)
            #expect(!state.userEditedBolus)
            #expect(state.amount == 4)
        }

        @Test("Clearing the field counts as typing") func clearing() {
            let state = screen()
            state.bolusFieldChanged(to: 0, isOtherFieldFocused: false)
            #expect(state.userEditedBolus)
            #expect(state.amount == 0)
        }

        @Test("External insulin never follows, and ticking it clears a filled-in dose") func external() {
            let state = screen()
            state.externalInsulin = true
            #expect(state.amount == 0)
            state.fillInFollowedBolus(now: now)
            #expect(state.amount == 0)
        }

        @Test("Ticking External keeps a typed dose") func externalKeepsTyped() {
            let state = screen()
            state.bolusFieldChanged(to: 2, isOtherFieldFocused: false)
            state.externalInsulin = true
            #expect(state.amount == 2)
        }

        @Test("After any change, a tap is refused until the dose is worked out again") func waitsForDose() {
            let changes: [(Treatments.StateModel) -> Void] = [
                { $0.carbs = 20 },
                { $0.date = $0.date.addingTimeInterval(-900) },
                { $0.useFattyMealCorrectionFactor = true },
                { $0.useSuperBolus = true },
                { $0.entryChanged() } // new glucose or a new loop result
            ]
            for change in changes {
                let state = screen()
                change(state)
                #expect(state.isWaitingForDose)
                #expect(!state.mayUseBolus(shown: 4, now: now))
            }
        }

        @Test("A typed dose does not wait for the calculation") func typedDoesNotWait() {
            let state = screen()
            state.bolusFieldChanged(to: 2, isOtherFieldFocused: false)
            state.carbs = 20
            #expect(state.mayUseBolus(shown: 2, now: now))
        }

        @Test("Glucose that went stale on the open screen clears the filled-in dose at the tap") func staleAtTap() {
            let state = screen()
            state.isActive = true
            let faceID = FaceIDStub()
            state.unlockmanager = faceID

            state.invokeTreatmentsTask(shownBolus: 4, now: now.addingTimeInterval(15 * 60))

            #expect(!state.isSubmitting)
            #expect(faceID.timesAsked == 0)
            #expect(state.amount == 0)
            #expect(state.bolusNotice == .oldGlucose)
        }

        @Test("Stale glucose does not touch a typed dose") func staleTypedDose() {
            let state = screen()
            state.bolusFieldChanged(to: 2, isOtherFieldFocused: false)
            #expect(state.mayUseBolus(shown: 2, now: now.addingTimeInterval(3600)))
            #expect(state.amount == 2)
        }

        @Test("A dose that changed behind the confirm dialog is refused") func changedBehindDialog() {
            let state = screen()
            state.insulinCalculated = 3
            state.fillInFollowedBolus(now: now)
            #expect(!state.mayUseBolus(shown: 4, now: now))
            #expect(state.bolusNotice == .doseChanged)
        }

        @Test("The recommendation can't be copied from stale glucose") func copyStale() {
            let state = screen()
            state.bolusFieldChanged(to: 2, isOtherFieldFocused: false)
            state.useRecommendation(now: now.addingTimeInterval(3600))
            #expect(state.amount == 2)
            #expect(state.bolusNotice == .oldGlucose)
            state.useRecommendation(now: now)
            #expect(state.amount == 4)
        }

        @Test("Two taps ask Face ID once, and a refusal saves nothing") func doubleTap() async throws {
            let state = screen()
            state.isActive = true
            let faceID = FaceIDStub()
            state.unlockmanager = faceID

            state.invokeTreatmentsTask(shownBolus: 4, now: now)
            state.invokeTreatmentsTask(shownBolus: 4, now: now)
            try await wait { faceID.timesAsked > 0 }
            state.invokeTreatmentsTask(shownBolus: 4, now: now)
            #expect(faceID.timesAsked == 1)

            // A new dose arriving during Face ID does not change the one on screen.
            state.insulinCalculated = 6
            state.fillInFollowedBolus(now: now)
            #expect(state.amount == 4)

            faceID.answer(false)
            try await wait { !state.isSubmitting }
            #expect(!state.addButtonPressed)
            #expect(!state.userEditedBolus)
        }

        @Test("If the screen was closed during Face ID, nothing is saved") func closedDuringFaceID() async throws {
            let state = screen()
            state.isActive = true
            let faceID = FaceIDStub()
            state.unlockmanager = faceID

            state.invokeTreatmentsTask(shownBolus: 4, now: now)
            try await wait { faceID.timesAsked > 0 }
            state.isActive = false
            faceID.answer(true)
            try await wait { !state.isSubmitting }
            #expect(!state.addButtonPressed)
        }
    }
#endif
