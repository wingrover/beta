import Foundation

/// Whether Beta may offer a bolus for some carbs outside its own screens, and how much. Pure rules, compiled into the
/// app and the widget extension (docs/plans/2026-12-22-widget-bolus-design.md).
enum BolusOffer: Codable, Equatable {
    /// Exactly what the calculator recommended, never rounded or trimmed.
    case dose(Decimal)
    case none(Reason)

    /// Older readings than this are not dosed on.
    static let maxGlucoseAge: TimeInterval = 10 * 60
    static let maxLoopAge: TimeInterval = 15 * 60
    /// Dates a little ahead are clock drift; further ahead means a clock change, so the age is unknown.
    static let maxClockDrift: TimeInterval = 60

    enum Reason: String, Codable, Error {
        case off
        case oldGlucose
        case noLoop
        case noData
        case pumpBusy
        case recentBolus
        case maxIOB
        case maxBolus
        case notNeeded

        /// Follows "No bolus:" on the widget.
        var text: String {
            switch self {
            case .off: return String(localized: "bolusing is off in settings")
            case .oldGlucose: return String(localized: "glucose is old")
            case .noLoop: return String(localized: "no recent loop")
            // Also shown while an earlier bolus is unconfirmed, which opening Beta clears.
            case .noData: return String(localized: "data missing, check Beta")
            case .pumpBusy: return String(localized: "pump not ready")
            case .recentBolus: return String(localized: "recent bolus")
            case .maxIOB: return String(localized: "over max IOB")
            case .maxBolus: return String(localized: "over max bolus")
            case .notNeeded: return String(localized: "none needed")
            }
        }
    }

    struct Inputs {
        /// The "Allow Bolusing with Shortcuts" setting.
        var allowed: Bool
        var glucoseDate: Date?
        var loopDate: Date
        var iobKnown: Bool
        var pumpReady: Bool
        /// The calculator's insulin on board dates from the last loop, so a bolus since then is missing from it.
        var bolusSinceLoop: Bool
        var recommended: Decimal
    }

    /// The first failing check wins, so the reason shown is the one to fix first.
    static func decide(_ inputs: Inputs, now: Date) -> BolusOffer {
        guard inputs.allowed else { return .none(.off) }
        guard let glucoseDate = inputs.glucoseDate, isRecent(glucoseDate, within: maxGlucoseAge, now: now) else {
            return .none(.oldGlucose)
        }
        guard isRecent(inputs.loopDate, within: maxLoopAge, now: now) else { return .none(.noLoop) }
        guard inputs.iobKnown else { return .none(.noData) }
        guard inputs.pumpReady else { return .none(.pumpBusy) }
        guard !inputs.bolusSinceLoop else { return .none(.recentBolus) }
        guard inputs.recommended > 0 else { return .none(.notNeeded) }
        return .dose(inputs.recommended)
    }

    private static func isRecent(_ date: Date, within limit: TimeInterval, now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age <= limit && age >= -maxClockDrift
    }
}

/// What is known about a bolus after asking for it.
enum BolusResult: Equatable {
    case started
    /// Only when it is certain that no insulin was given.
    case notGiven(reason: String)
    /// The pump may have received the command.
    case unknown
}
