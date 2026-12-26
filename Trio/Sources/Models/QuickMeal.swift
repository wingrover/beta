import Foundation

/// The rules behind the meal screen's filled-in bolus (docs/plans/2026-10-06-quick-meal-design.md).
enum QuickMeal {
    static let maxGlucoseAge: TimeInterval = 15 * 60

    /// False when there is no reading, or when its date is so far ahead that its age can't be known.
    static func isGlucoseFresh(_ date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        return isRecent(date, within: maxGlucoseAge, now: now)
    }

    private static func isRecent(_ date: Date, within limit: TimeInterval, now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age <= limit && age >= -BolusOffer.maxClockDrift
    }

    /// Which of the figures behind Beta's dose is too old to dose on, or nil if none is.
    static func tooOld(glucoseDate: Date?, loopDate: Date, now: Date) -> Notice? {
        guard isGlucoseFresh(glucoseDate, now: now) else { return .oldGlucose }
        guard isRecent(loopDate, within: BolusOffer.maxLoopAge, now: now) else { return .oldLoop }
        return nil
    }

    /// The bolus to fill in, or nil when the user has entered their own and it must be left alone.
    static func followedBolus(
        recommended: Decimal, glucoseDate: Date?, loopDate: Date, now: Date, userEdited: Bool
    ) -> Decimal? {
        if userEdited { return nil }
        guard tooOld(glucoseDate: glucoseDate, loopDate: loopDate, now: now) == nil else { return 0 }
        return max(recommended, 0)
    }

    /// The button's label, or nil when the screen's older labels say it better.
    static func screenLabel(carbs: Decimal, units: Decimal, hasFatOrProtein: Bool) -> String? {
        if hasFatOrProtein {
            return units > 0 ? String(localized: "Log meal + bolus \(units.formatted()) U") : nil
        }
        switch (carbs > 0, units > 0) {
        case (true, true): return String(localized: "Log \(carbs.formatted()) g + bolus \(units.formatted()) U")
        case (true, false): return String(localized: "Log \(carbs.formatted()) g")
        case (false, true): return String(localized: "Bolus \(units.formatted()) U")
        case (false, false): return nil
        }
    }

    /// The orange line under the bolus field.
    enum Notice: Equatable {
        case oldGlucose
        case oldLoop
        case doseChanged
        case refused(BolusOffer.Reason)
        /// Face ID was cancelled or failed.
        case notUnlocked(String)

        var text: String {
            switch self {
            case .oldGlucose:
                return String(localized: "Glucose is over 15 min old: enter the bolus yourself")
            case .oldLoop:
                return String(localized: "No recent loop: enter the bolus yourself")
            case .doseChanged:
                return String(localized: "The dose was updated, so nothing was saved. Check it and tap again.")
            case let .refused(reason):
                return String(localized: "Nothing was saved: \(reason.text).")
            case let .notUnlocked(message):
                return message + " " + String(localized: "Nothing was saved.")
            }
        }
    }

    /// What to tell the user when the pump did not take the bolus, or nil if it did.
    static func pumpFailureText(_ result: BolusResult, mealSaved: Bool) -> String? {
        switch (result, mealSaved) {
        case (.started, _):
            return nil
        case (.notGiven, true):
            return String(localized: "The meal was saved, but the bolus was not given.")
        case (.notGiven, false):
            return String(localized: "The bolus was not given.")
        case (.unknown, true):
            return String(
                localized: "The meal was saved. The pump did not confirm the bolus. Check pump history before giving more."
            )
        case (.unknown, false):
            return String(localized: "The pump did not confirm the bolus. Check pump history before giving more.")
        }
    }
}
