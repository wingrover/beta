import Foundation

/// Rules and shared state for the Home Screen carb widget (docs/plans/2026-12-22-carb-widget-design.md), and for the
/// bolus it can give with the carbs (docs/plans/2026-12-22-widget-bolus-design.md).
/// Compiled into both the app and the LiveActivity widget extension. Choosing an amount runs in the extension, so
/// it does not wait for the app to wake; logging runs in the app.
///
/// Logged carbs feed the insulin algorithm, so a tap that is late, repeated or aimed at an amount that is no
/// longer selected must log nothing. A bolus is only ever the dose shown on the button that was tapped, and is never
/// said to be "not given" unless that is certain.
enum CarbWidget {
    static let kind = "CarbWidget"
    static let presets = [15, 30, 45, 60]
    static let selectionLifetime: TimeInterval = 30
    static let staleAfter: TimeInterval = 10 * 60
    /// A save that has not reported back by now is shown as "check Beta", never as logged.
    static let savingLimit: TimeInterval = 30
    /// A save or a bolus may only begin this soon after its claim. Kept below `savingLimit`, so neither can arrive
    /// late behind a widget that has already offered a new choice.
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
        /// The bolus for each preset, worked out ahead by the app. Optional, so a snapshot from an older build decodes.
        var doses: [Int: BolusOffer]?
        /// When the loop last worked out the figures the doses come from.
        var determinedAt: Date?
        /// Stored with `doses`, which are worked out as if there had been no recent bolus.
        var history: BolusOffer.History?

        /// The bolus for an amount tapped now, nil if none has been worked out.
        func offer(grams: Int, at now: Date) -> BolusOffer? {
            guard let offer = doses?[grams], let history else { return nil }
            if case let .dose(units) = offer, history.blocks(units, at: now) { return .some(.none(.recentBolus)) }
            return offer
        }

        /// Doses belong to the glucose, loop and settings they came from, so a change in any of them drops the old ones.
        func keepingDoses(from old: Snapshot?) -> Snapshot {
            guard var old else { return self }
            let (doses, history) = (old.doses, old.history)
            old.doses = self.doses
            old.history = self.history
            guard old == self else { return self }
            var kept = self
            kept.doses = doses
            kept.history = history
            return kept
        }

        /// Doses are only read when an amount is tapped, which redraws the widget anyway. iOS limits redraws.
        func looksDifferent(from old: Snapshot?) -> Bool {
            guard var old else { return true }
            old.doses = doses
            old.determinedAt = determinedAt
            old.history = history
            return old != self
        }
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

    /// Every decimal the dose has: 3.15 must never be shown as 3.2.
    static func unitsText(_ units: Decimal, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = max(0, -units.exponent)
        return formatter.string(from: units as NSDecimalNumber) ?? "\(units)"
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
        /// The bolus shown with these carbs, fixed when they were chosen.
        var offer: BolusOffer?
        /// True when the app made this choice itself, because the dose moved before it could be given.
        var doseChanged: Bool?

        func isLive(at now: Date) -> Bool {
            let age = now.timeIntervalSince(selectedAt)
            return age >= 0 && age < CarbWidget.selectionLifetime
        }

        /// The bolus to show with these carbs, or why there is none.
        func shownOffer(reading: Reading?, at now: Date) -> BolusOffer {
            guard let reading, !reading.isStale(at: now) else { return .none(.oldGlucose) }
            return offer ?? .none(.notReady)
        }
    }

    struct Saving: Codable, Equatable {
        var id: String
        var grams: Int
        var startedAt: Date
        /// The bolus being given with the carbs, nil for carbs only.
        var units: Decimal?

        func isOverdue(at now: Date) -> Bool {
            let age = now.timeIntervalSince(startedAt)
            return age >= CarbWidget.savingLimit || age < 0
        }

        var overdueText: String {
            guard let units else {
                return String(localized: "\(grams) g may not be logged. Check Beta before adding it again.")
            }
            return String(localized: "\(grams) g and \(CarbWidget.unitsText(units)) U may have gone through. Check Beta.")
        }
    }

    enum Outcome: Codable, Equatable {
        case logged(grams: Int, at: Date)
        /// Nothing was logged and no bolus was given.
        case failed(message: String, at: Date)
        /// Carbs logged and the bolus started.
        case bolused(grams: Int, units: Decimal, at: Date)
        /// Carbs logged, and it is certain that no bolus was given.
        case bolusNotGiven(grams: Int, reason: String, at: Date)
        /// Carbs logged, but the bolus may or may not have been given.
        case bolusUnknown(grams: Int, units: Decimal, at: Date)

        var date: Date {
            switch self {
            case let .bolused(_, _, date),
                 let .bolusNotGiven(_, _, date),
                 let .bolusUnknown(_, _, date),
                 let .failed(_, date),
                 let .logged(_, date): return date
            }
        }
    }

    enum Claim: Equatable {
        case claimed(Selection)
        /// A second tap on a "Log" that has already been taken: nothing to do and nothing to report.
        case alreadyClaimed
        case expired
        /// The button showed an amount, or a bolus, that is no longer the one on offer.
        case superseded
    }

    struct State: Codable, Equatable {
        var selection: Selection?
        var saving: Saving?
        var outcome: Outcome?
        var lastClaimedID: String?
        /// The last claim whose result was recorded, so that only the first result counts.
        var finishedID: String?
        /// The last selection a tap on "Log" used up, whether or not it was logged.
        var closedSelectionID: String?
        /// A bolus was claimed and its result is not known. No other bolus is offered until it is, or Beta is opened.
        var unsettledBolus = false
        /// The claim that bolus belongs to. Kept apart from `lastClaimedID`, which a later carbs-only claim replaces.
        var bolusClaimID: String?
        /// A choice the app made because the dose changed. Kept apart from `selection`, which the extension writes.
        var reoffer: Selection?

        /// The amount "Log" may offer. None while a save is running, even if a choice slipped in beside it.
        func liveSelection(at now: Date) -> Selection? {
            guard !isSaving(at: now) else { return nil }
            guard var live = selection, live.isLive(at: now) else { return nil }
            live.offer = allowed(live.offer)
            return live
        }

        func isSaving(at now: Date) -> Bool {
            saving.map { !$0.isOverdue(at: now) } ?? false
        }

        /// No dose may be shown while an earlier one is unaccounted for.
        private func allowed(_ offer: BolusOffer?) -> BolusOffer? {
            if unsettledBolus, case .dose = offer { return BolusOffer.none(.noData) }
            return offer
        }

        /// `maxCarbs` is nil until the app has written its first snapshot; `claim`'s caller always enforces the live limit.
        mutating func select(_ grams: Int, offer: BolusOffer?, maxCarbs: Decimal?, now: Date) {
            guard !isSaving(at: now), CarbWidget.isAllowed(grams, maxCarbs: maxCarbs) else { return }
            selection = Selection(id: UUID().uuidString, grams: grams, selectedAt: now, offer: allowed(offer))
        }

        /// Takes the selection so that it can be used once, whatever happens next.
        mutating func claim(id: String, withBolus: Bool, now: Date) -> Claim {
            if id == lastClaimedID || isSaving(at: now) { return .alreadyClaimed }
            guard let current = selection else { return .expired }
            selection = nil
            closedSelectionID = current.id
            guard current.id == id else { return .superseded }
            guard current.isLive(at: now) else { return .expired }
            var units: Decimal?
            if withBolus {
                guard case let .dose(shown) = allowed(current.offer) else { return .superseded }
                units = shown
                // Unsettled from the start: if Beta is killed at any point from here, it stays that way.
                unsettledBolus = true
                bolusClaimID = id
            }
            lastClaimedID = id
            saving = Saving(id: id, grams: current.grams, startedAt: now, units: units)
            outcome = nil
            return .claimed(current)
        }

        /// The last check before saving carbs, and again before a bolus: this claim is still the current one, and still recent.
        func maySave(id: String, now: Date) -> Bool {
            guard let saving, saving.id == id else { return false }
            let age = now.timeIntervalSince(saving.startedAt)
            return age >= 0 && age < CarbWidget.saveStartLimit
        }

        /// Ends a claim that wrote nothing because the dose had moved, and offers the new dose as a new choice.
        mutating func offerAgain(_ selection: Selection, offer: BolusOffer, now: Date) {
            guard let saving, saving.id == selection.id else { return }
            if saving.units != nil { settleBolus() }
            self.saving = nil
            finishedID = selection.id
            reoffer = Selection(
                id: UUID().uuidString, grams: selection.grams, selectedAt: now, offer: offer, doseChanged: true
            )
        }

        /// Records how a claimed save ended, and returns whether it counted. Only the first result does, and only
        /// while no newer claim has been made. It still counts after `appOpened` has cleared an overdue save.
        /// A certain result settles its bolus even when a newer claim means it is no longer shown.
        @discardableResult mutating func finish(id: String, _ outcome: Outcome) -> Bool {
            if case .bolusUnknown = outcome {} else if id == bolusClaimID { settleBolus() }
            guard id == lastClaimedID, id != finishedID else { return false }
            finishedID = id
            if case .bolusUnknown = outcome {
                unsettledBolus = true
                bolusClaimID = id
            }
            saving = nil
            self.outcome = outcome
            return true
        }

        /// Explains a tap that claimed nothing, without hiding a save that is running or unaccounted for, or what
        /// happened to a bolus.
        mutating func reject(_ outcome: Outcome) {
            guard saving == nil else { return }
            switch self.outcome {
            case .bolused,
                 .bolusNotGiven,
                 .bolusUnknown: return
            case .failed,
                 .logged,
                 nil: self.outcome = outcome
            }
        }

        /// Beta's own screens show what was really logged and given, so opening it settles a bolus that never reported
        /// back. A save that is still running keeps its claim. `Store.appOpened` also waits for a running bolus.
        mutating func appOpened(now: Date) {
            guard !isSaving(at: now) else { return }
            saving = nil
            settleBolus()
        }

        private mutating func settleBolus() {
            unsettledBolus = false
            bolusClaimID = nil
        }
    }

    static func isAllowed(_ grams: Int, maxCarbs: Decimal?) -> Bool {
        guard grams > 0 else { return false }
        return maxCarbs.map { Decimal(grams) <= $0 } ?? true
    }
}

extension CarbWidget.State {
    /// By hand only so that `unsettledBolus` may be missing: failing to decode would forget which choices were used.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        selection = try values.decodeIfPresent(CarbWidget.Selection.self, forKey: .selection)
        saving = try values.decodeIfPresent(CarbWidget.Saving.self, forKey: .saving)
        outcome = try values.decodeIfPresent(CarbWidget.Outcome.self, forKey: .outcome)
        lastClaimedID = try values.decodeIfPresent(String.self, forKey: .lastClaimedID)
        finishedID = try values.decodeIfPresent(String.self, forKey: .finishedID)
        closedSelectionID = try values.decodeIfPresent(String.self, forKey: .closedSelectionID)
        unsettledBolus = try values.decodeIfPresent(Bool.self, forKey: .unsettledBolus) ?? false
        bolusClaimID = try values.decodeIfPresent(String.self, forKey: .bolusClaimID)
        reoffer = try values.decodeIfPresent(CarbWidget.Selection.self, forKey: .reoffer)
    }
}

// By hand only so that doses are stored as text. See `BolusOffer.StoredUnits`.

extension CarbWidget.Saving {
    private enum CodingKeys: String, CodingKey {
        case id
        case grams
        case startedAt
        case units
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        grams = try values.decode(Int.self, forKey: .grams)
        startedAt = try values.decode(Date.self, forKey: .startedAt)
        units = try values.decodeIfPresent(BolusOffer.StoredUnits.self, forKey: .units)?.value
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(grams, forKey: .grams)
        try values.encode(startedAt, forKey: .startedAt)
        try values.encodeIfPresent(units.map(BolusOffer.StoredUnits.init(value:)), forKey: .units)
    }
}

extension CarbWidget.Outcome {
    private enum CodingKeys: String, CodingKey {
        case logged
        case failed
        case bolused
        case bolusNotGiven
        case bolusUnknown
    }

    private enum DetailKeys: String, CodingKey {
        case grams
        case units
        case message
        case reason
        case at
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let kind = values.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No outcome"))
        }
        let details = try values.nestedContainer(keyedBy: DetailKeys.self, forKey: kind)
        let date = try details.decode(Date.self, forKey: .at)
        func grams() throws -> Int { try details.decode(Int.self, forKey: .grams) }
        func units() throws -> Decimal { try details.decode(BolusOffer.StoredUnits.self, forKey: .units).value }
        switch kind {
        case .logged: self = .logged(grams: try grams(), at: date)
        case .failed: self = .failed(message: try details.decode(String.self, forKey: .message), at: date)
        case .bolused: self = .bolused(grams: try grams(), units: try units(), at: date)
        case .bolusNotGiven:
            self = .bolusNotGiven(grams: try grams(), reason: try details.decode(String.self, forKey: .reason), at: date)
        case .bolusUnknown: self = .bolusUnknown(grams: try grams(), units: try units(), at: date)
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        func write(_ kind: CodingKeys, grams: Int? = nil, units: Decimal? = nil) throws -> KeyedEncodingContainer<DetailKeys> {
            var details = values.nestedContainer(keyedBy: DetailKeys.self, forKey: kind)
            try details.encodeIfPresent(grams, forKey: .grams)
            try details.encodeIfPresent(units.map(BolusOffer.StoredUnits.init(value:)), forKey: .units)
            try details.encode(date, forKey: .at)
            return details
        }
        switch self {
        case let .logged(grams, _): _ = try write(.logged, grams: grams)
        case let .failed(message, _):
            var details = try write(.failed)
            try details.encode(message, forKey: .message)
        case let .bolused(grams, units, _): _ = try write(.bolused, grams: grams, units: units)
        case let .bolusNotGiven(grams, reason, _):
            var details = try write(.bolusNotGiven, grams: grams)
            try details.encode(reason, forKey: .reason)
        case let .bolusUnknown(grams, units, _): _ = try write(.bolusUnknown, grams: grams, units: units)
        }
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
        /// Boluses this process is still waiting for the pump to answer. In memory on purpose: if Beta is killed, nothing
        /// is waiting any more, and opening it must settle what was left. Guarded by `appLock`.
        private static var runningBoluses = Set<String>()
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
            // The newer of the extension's choice and the app's. The older one never comes back, even once the newer
            // one is closed, so a choice already used cannot be used again.
            var newest = selection
            if let reoffer = state.reoffer, reoffer.selectedAt >= selection?.selectedAt ?? .distantPast { newest = reoffer }
            state.selection = newest?.id == state.closedSelectionID ? nil : newest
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

        func bolusStarted(id: String) {
            Self.appLock.lock()
            defer { Self.appLock.unlock() }
            Self.runningBoluses.insert(id)
        }

        func bolusReturned(id: String) {
            Self.appLock.lock()
            defer { Self.appLock.unlock() }
            Self.runningBoluses.remove(id)
        }

        /// Settles what Beta's own screens now show, but never a bolus the pump may still be about to give.
        /// Returns whether anything changed.
        @discardableResult func appOpened(now: Date) -> Bool {
            update { state in
                if let id = state.bolusClaimID, Self.runningBoluses.contains(id) { return false }
                let before = state
                state.appOpened(now: now)
                return state != before
            }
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
