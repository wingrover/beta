import Foundation

/// The rules behind the meal screen's filled-in bolus (docs/plans/2026-10-06-quick-meal-design.md).
enum QuickMeal {
    static let maxGlucoseAge: TimeInterval = 15 * 60

    /// False when there is no reading, or when its date is so far ahead that its age can't be known.
    static func isGlucoseFresh(_ date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        let age = now.timeIntervalSince(date)
        return age <= maxGlucoseAge && age >= -BolusOffer.maxClockDrift
    }

    /// The bolus to fill in, or nil when the user has entered their own and it must be left alone.
    static func followedBolus(recommended: Decimal, glucoseDate: Date?, now: Date, userEdited: Bool) -> Decimal? {
        if userEdited { return nil }
        guard isGlucoseFresh(glucoseDate, now: now) else { return 0 }
        return max(recommended, 0)
    }

    /// The button's label, or nil when there is nothing to log or give.
    static func screenLabel(carbs: Decimal, units: Decimal) -> String? {
        switch (carbs > 0, units > 0) {
        case (true, true): return String(localized: "Log \(carbs.formatted()) g + bolus \(units.formatted()) U")
        case (true, false): return String(localized: "Log \(carbs.formatted()) g")
        case (false, true): return String(localized: "Bolus \(units.formatted()) U")
        case (false, false): return nil
        }
    }
}
