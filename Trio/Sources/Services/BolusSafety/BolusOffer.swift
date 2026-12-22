import Foundation

/// Whether Beta may offer a bolus for some carbs outside its own screens, and how much. Pure rules, compiled into the
/// app and the widget extension (docs/plans/2026-12-22-widget-bolus-design.md).
enum BolusOffer: Equatable {
    /// Exactly what the calculator recommended, never trimmed to fit.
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
        /// No dose has been worked out for the glucose shown.
        case notReady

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
            // Also the calculator's answer when glucose is, or is predicted to be, too low for a bolus.
            case .notNeeded: return String(localized: "none recommended")
            case .notReady: return String(localized: "dose not ready, choose again")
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
        /// A bolus is missing from the calculator's insulin on board. See `hasMissedBolus`.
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

// MARK: - Boluses the calculator has not counted

extension BolusOffer {
    struct PastBolus {
        var date: Date
        /// Given by the loop itself. A bolus the pump does not label counts as this too.
        var isSMB: Bool
    }

    /// A bolus this soon before the calculator's figures may not have been in the pump history they were made from.
    static let historyDelay: TimeInterval = 60

    /// Whether the calculator's insulin on board lacks a bolus that nothing else will take into account.
    ///
    /// The loop gives its small bolus just after working out insulin on board, so after most loops one is missing until
    /// the next. That alone is left to the recent-bolus check, which refuses once they reach 20% of the dose, but only
    /// while that check still counts them: from `weighedSince`.
    static func hasMissedBolus(_ boluses: [PastBolus], determinedAt: Date, weighedSince: Date) -> Bool {
        boluses.contains { bolus in
            bolus.date > determinedAt.addingTimeInterval(-historyDelay) && !(bolus.isSMB && bolus.date > weighedSince)
        }
    }
}

// MARK: - Exact doses

extension BolusOffer {
    /// Pump volumes arrive as `Double`, which can turn 3.15 into 3.1499999999999995904. No pump has steps finer than 0.001 U.
    static func cleaned(_ units: Decimal) -> Decimal {
        var raw = units
        var result = Decimal()
        NSDecimalRound(&result, &raw, 3, .plain)
        return result
    }

    /// The dose as the pump takes it, or nil if the pump would give a different amount. `rounding` is the pump's own.
    static func deliverable(_ units: Decimal, rounding: (Double) -> Double) -> Double? {
        guard units > 0, let amount = Double(StoredUnits(value: units).text), rounding(amount) == amount else { return nil }
        return amount
    }

    /// A dose in JSON, as text: as a number, some iOS versions read it through `Double` and change its last digits.
    struct StoredUnits: Codable {
        let value: Decimal

        /// The same in every language, always with a decimal point.
        var text: String {
            var units = value
            return NSDecimalString(&units, Locale(identifier: "en_US_POSIX"))
        }

        init(value: Decimal) { self.value = value }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let stored = try container.decode(String.self)
            // Decimal(string:) stops at the first character it can't read, so "3,15" would become 3.
            guard let value = Decimal(string: stored, locale: Locale(identifier: "en_US_POSIX")),
                  StoredUnits(value: value).text == stored
            else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a dose") }
            self.value = value
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(text)
        }
    }
}

extension BolusOffer: Codable {
    private enum CodingKeys: String, CodingKey {
        case dose
        case reason
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let units = try values.decodeIfPresent(StoredUnits.self, forKey: .dose) {
            self = .dose(units.value)
        } else {
            self = .none(try values.decode(Reason.self, forKey: .reason))
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .dose(units): try values.encode(StoredUnits(value: units), forKey: .dose)
        case let .none(reason): try values.encode(reason, forKey: .reason)
        }
    }
}

// MARK: - Results

/// What is known about a bolus after asking for it.
enum BolusResult: Equatable {
    case started
    /// Only when it is certain that no insulin was given.
    case notGiven(reason: String)
    /// The pump may have received the command.
    case unknown

    static var tooLate: BolusResult { .notGiven(reason: String(localized: "Beta took too long")) }

    /// Reads the answer of `APSManager.enactBolus`. Its refusal before asking the pump is the only failure that is
    /// certain, and only its text tells it apart, so this must stay the same key and comment as there.
    init(enacted success: Bool, message: String) {
        let refusal = String(localized: "Error! Failed to enact bolus.", comment: "Error message for enacting a bolus")
        if success {
            self = .started
        } else if message == refusal {
            self = .notGiven(reason: BolusOffer.Reason.pumpBusy.text)
        } else {
            self = .unknown
        }
    }
}
