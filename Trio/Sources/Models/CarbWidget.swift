import Foundation

/// Rules and shared state for the Home Screen carb widget (docs/plans/2026-12-22-carb-widget-design.md).
/// Compiled into both the app and the LiveActivity widget extension. Choosing an amount runs in the extension, so
/// it does not wait for the app to wake; logging runs in the app.
///
/// Logged carbs feed the insulin algorithm, so a tap that is late, repeated or aimed at an amount that is no
/// longer selected must log nothing. The widget never suggests or delivers a bolus.
enum CarbWidget {
    static let kind = "CarbWidget"
    static let presets = [15, 30, 45, 60]
    static let customStep = 10
    static let selectionLifetime: TimeInterval = 10
    static let staleAfter: TimeInterval = 10 * 60
    /// A save that has not reported back by now is shown as "check Beta", never as logged.
    static let savingLimit: TimeInterval = 30
    /// A save may only begin this soon after its claim. Kept below `savingLimit`, so carbs can never arrive late
    /// behind a widget that has already offered a new choice.
    static let saveStartLimit: TimeInterval = 25
    static let outcomeLifetime: TimeInterval = 10 * 60
    /// A change is only shown between readings at most this far apart.
    static let maxDeltaGap: TimeInterval = 15 * 60
}

// MARK: - Glucose

extension CarbWidget {
    /// Glucose is always mg/dL here; it is converted only for display.
    struct Reading: Codable, Equatable {
        var glucose: Int
        var previous: Int?
        var trend: String?
        var date: Date

        init(glucose: Int, date: Date, trend: String?, previous: (glucose: Int, date: Date)?) {
            self.glucose = glucose
            self.date = date
            self.trend = trend
            if let previous, date.timeIntervalSince(previous.date) <= CarbWidget.maxDeltaGap {
                self.previous = previous.glucose
            }
        }

        /// Older than 10 minutes, or dated in the future (a clock change), which cannot be trusted either.
        func isStale(at now: Date) -> Bool {
            let age = now.timeIntervalSince(date)
            return age > CarbWidget.staleAfter || age < -60
        }
    }

    struct Snapshot: Codable, Equatable {
        var reading: Reading?
        var units: String
        var high: Decimal
        var low: Decimal
        var target: Decimal
        var colorScheme: String
        var maxCarbs: Decimal
    }

    static func glucoseText(_ mgdL: Int, units: String) -> String {
        let isMmol = units == GlucoseUnits.mmolL.rawValue
        return format(isMmol ? mgdL.asMmolL : Decimal(mgdL), fractionDigits: isMmol ? 1 : 0, signed: false)
    }

    /// The difference between the two displayed values, as the Live Activity shows it.
    static func deltaText(_ reading: Reading, units: String) -> String? {
        guard let previous = reading.previous else { return nil }
        let isMmol = units == GlucoseUnits.mmolL.rawValue
        let delta = isMmol ? reading.glucose.asMmolL - previous.asMmolL : Decimal(reading.glucose - previous)
        return format(delta, fractionDigits: isMmol ? 1 : 0, signed: true)
    }

    static func ageText(of date: Date, at now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return String(localized: "now") }
        if minutes < 60 { return String(localized: "\(minutes) min ago") }
        return String(localized: "\(minutes / 60) h ago")
    }

    private static func format(_ value: Decimal, fractionDigits: Int, signed: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = fractionDigits
        formatter.maximumFractionDigits = fractionDigits
        if signed { formatter.positivePrefix = formatter.plusSign }
        return formatter.string(from: value as NSDecimalNumber) ?? "\(value)"
    }
}

// MARK: - Choosing and claiming an amount

extension CarbWidget {
    struct Selection: Codable, Equatable {
        /// New for every choice, and carried by the "Log" button that shows it, so a tap can only log what it displayed.
        var id: String
        var grams: Int
        var selectedAt: Date

        func isLive(at now: Date) -> Bool {
            let age = now.timeIntervalSince(selectedAt)
            return age >= 0 && age < CarbWidget.selectionLifetime
        }
    }

    struct Saving: Codable, Equatable {
        var id: String
        var grams: Int
        var startedAt: Date

        func isOverdue(at now: Date) -> Bool {
            let age = now.timeIntervalSince(startedAt)
            return age >= CarbWidget.savingLimit || age < 0
        }
    }

    enum Outcome: Codable, Equatable {
        case logged(grams: Int, at: Date)
        case failed(message: String, at: Date)

        var date: Date {
            switch self {
            case let .failed(_, date),
                 let .logged(_, date): return date
            }
        }
    }

    enum Claim: Equatable {
        case claimed(Selection)
        /// A second tap on a "Log" that has already been taken: nothing to do and nothing to report.
        case alreadyClaimed
        case expired
        /// The button showed an amount that is no longer the selected one.
        case superseded
    }

    struct State: Codable, Equatable {
        var selection: Selection?
        var saving: Saving?
        var outcome: Outcome?
        var lastClaimedID: String?
        /// The last selection a tap on "Log" used up, whether or not it was logged.
        var closedSelectionID: String?

        /// The amount "Log" may offer. None while a save is running, even if a choice slipped in beside it.
        func liveSelection(at now: Date) -> Selection? {
            guard !isSaving(at: now) else { return nil }
            return selection.flatMap { $0.isLive(at: now) ? $0 : nil }
        }

        func isSaving(at now: Date) -> Bool {
            saving.map { !$0.isOverdue(at: now) } ?? false
        }

        /// `maxCarbs` is nil until the app has written its first snapshot; `claim`'s caller always enforces the live limit.
        mutating func select(_ grams: Int, maxCarbs: Decimal?, now: Date) {
            guard !isSaving(at: now), CarbWidget.isAllowed(grams, maxCarbs: maxCarbs) else { return }
            selection = Selection(id: UUID().uuidString, grams: grams, selectedAt: now)
        }

        /// -/+ move the current choice, or start from 0 g when nothing is chosen. Going to 0 g or below clears it.
        mutating func adjust(by delta: Int, maxCarbs: Decimal?, now: Date) {
            guard !isSaving(at: now) else { return }
            let grams = (liveSelection(at: now)?.grams ?? 0) + delta
            if grams <= 0 { selection = nil } else { select(grams, maxCarbs: maxCarbs, now: now) }
        }

        /// Takes the selection so that it can be logged once, whatever happens next.
        mutating func claim(id: String, now: Date) -> Claim {
            if id == lastClaimedID || isSaving(at: now) { return .alreadyClaimed }
            guard let current = selection else { return .expired }
            selection = nil
            closedSelectionID = current.id
            guard current.id == id else { return .superseded }
            guard current.isLive(at: now) else { return .expired }
            lastClaimedID = id
            saving = Saving(id: id, grams: current.grams, startedAt: now)
            outcome = nil
            return .claimed(current)
        }

        /// The last check before writing: this claim is still the current one, and still recent.
        func maySave(id: String, now: Date) -> Bool {
            guard let saving, saving.id == id else { return false }
            let age = now.timeIntervalSince(saving.startedAt)
            return age >= 0 && age < CarbWidget.saveStartLimit
        }

        /// Records how a claimed save ended. Ignored when that save is no longer the current one.
        mutating func finish(id: String, _ outcome: Outcome) {
            guard saving?.id == id else { return }
            saving = nil
            self.outcome = outcome
        }

        /// Explains a tap that claimed nothing, without hiding a save that is running or unaccounted for.
        mutating func reject(_ outcome: Outcome) {
            guard saving == nil else { return }
            self.outcome = outcome
        }
    }

    static func isAllowed(_ grams: Int, maxCarbs: Decimal?) -> Bool {
        guard grams > 0 else { return false }
        return maxCarbs.map { Decimal(grams) <= $0 } ?? true
    }
}

// MARK: - App group storage

extension CarbWidget {
    /// Small JSON values in the app-group UserDefaults.
    ///
    /// Each value has one writer: the extension writes the selection, the app everything else. Neither can undo
    /// the other's write, so a choice made during a claim can never bring back an amount already logged.
    struct Store {
        private static let appLock = NSLock()
        private static let selectionLock = NSLock()
        private static let snapshotKey = "carbWidget.snapshot"
        private static let stateKey = "carbWidget.state"
        private static let selectionKey = "carbWidget.selection"

        private let defaults: UserDefaults

        init(defaults: UserDefaults) {
            self.defaults = defaults
        }

        /// nil when the target has no app group, e.g. a build signed without the entitlement.
        static var shared: Store? {
            guard let suite = Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String,
                  let defaults = UserDefaults(suiteName: suite)
            else { return nil }
            return Store(defaults: defaults)
        }

        var snapshot: Snapshot? {
            get { read(Self.snapshotKey) }
            nonmutating set { write(newValue, Self.snapshotKey) }
        }

        var state: State {
            var state: State = read(Self.stateKey) ?? State()
            let selection: Selection? = read(Self.selectionKey)
            state.selection = selection?.id == state.closedSelectionID ? nil : selection
            // A newer choice replaces the last result. A save that never reported back stays visible.
            if let selection, let outcome = state.outcome, selection.selectedAt > outcome.date { state.outcome = nil }
            return state
        }

        /// For the extension: saves only the selection.
        func choose(_ change: (inout State) -> Void) {
            Self.selectionLock.lock()
            defer { Self.selectionLock.unlock() }
            var state = self.state
            change(&state)
            write(state.selection, Self.selectionKey)
        }

        /// For the app: saves everything except the selection. The lock makes a claim atomic, so a double tap logs once.
        @discardableResult func update<Result>(_ change: (inout State) -> Result) -> Result {
            Self.appLock.lock()
            defer { Self.appLock.unlock() }
            var state = self.state
            let result = change(&state)
            state.selection = nil
            write(state, Self.stateKey)
            return result
        }

        private func read<Value: Decodable>(_ key: String) -> Value? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
        }

        private func write<Value: Encodable>(_ value: Value?, _ key: String) {
            defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
        }
    }
}

// MARK: - Timeline

extension CarbWidget {
    /// Moments when the widget's picture changes without the app doing anything: the age ticking over, the reading
    /// going stale, the selection expiring, a save going overdue, an old result clearing.
    static func changeDates(snapshot: Snapshot?, state: State, after now: Date) -> [Date] {
        var dates: [Date] = []
        if let reading = snapshot?.reading {
            let minutes = Array(1 ... 20) + Array(stride(from: 25, through: 60, by: 5)) + (2 ... 12).map { $0 * 60 }
            dates += minutes.map { reading.date.addingTimeInterval(TimeInterval($0 * 60)) }
            dates.append(reading.date.addingTimeInterval(staleAfter + 1))
        }
        if let selection = state.selection { dates.append(selection.selectedAt.addingTimeInterval(selectionLifetime)) }
        if let saving = state.saving { dates.append(saving.startedAt.addingTimeInterval(savingLimit)) }
        if let outcome = state.outcome { dates.append(outcome.date.addingTimeInterval(outcomeLifetime)) }
        return Array(Set(dates.filter { $0 > now })).sorted()
    }
}
