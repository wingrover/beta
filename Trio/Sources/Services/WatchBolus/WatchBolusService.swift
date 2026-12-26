import Foundation

/// What Beta knows right now. Figures it doesn't have are `nil`, never a guess.
struct WatchBolusStatus {
    /// mg/dL.
    var glucose: Int?
    var glucoseDate: Date?
    var trend: String
    var mmol: Bool
    var iob: Decimal?
    /// The smallest change in dose the pump can give. It must be a whole number of hundredths of a unit.
    var step: Decimal
    var maxBolus: Decimal
    var maxCarbs: Decimal
    /// The user's setting that lets a bolus be given from outside the app.
    var allowed: Bool
    var pumpBusy: Bool
}

/// The pump's answer to a dose. `refused` only if it is certain that nothing was sent.
enum WatchBolusEnact { case accepted, refused, unknown }

/// Beta's suggested dose, or why it couldn't work one out. A real suggestion of 0 is `units(0)`.
enum WatchBolusSuggestion { case units(Decimal), none(WatchBolus.Reason) }

/// Everything the service needs from the rest of Beta, so that the rules can be tested without a pump.
struct WatchBolusActions {
    var status: () async -> WatchBolusStatus
    var suggest: (_ grams: Int) async -> WatchBolusSuggestion
    /// The safety checks on a dose. `nil` means it passed.
    var check: (_ units: Decimal) async -> WatchBolus.Reason?
    var saveCarbs: (_ grams: Int) async throws -> Void
    var enact: (_ units: Decimal) async -> WatchBolusEnact
    /// `true` only if the pump confirmed it stopped.
    var cancel: () async -> Bool
}

/// Decides whether a request from the watch gives insulin, and in what order things happen.
///
/// An actor runs one piece of code at a time, but at every `await` it can start on another request. So a dose is
/// protected by two things that happen together, with no `await` between them: the ledger uses up the offer, and
/// `dose` is set. While `dose` is set, no other dose or offer gets through.
actor WatchBolusService {
    /// iOS can freeze Beta at any `await` and wake it minutes later. An offer or dose held up this long is dropped.
    private static let timeLimit: TimeInterval = 25
    private static let maxGlucoseAge: TimeInterval = 10 * 60
    /// Clocks differ a little, so a reading can seem to come from slightly in the future.
    private static let maxGlucoseLead: TimeInterval = 60

    private let ledger: WatchBolusLedger
    private let actions: WatchBolusActions
    private let now: () -> Date

    /// The one dose under way, from using up its offer until its outcome is recorded.
    private var dose: Dose?
    /// Lets an offer notice that a dose was started while its suggestion was being worked out.
    private var dosesStarted = 0

    init(ledger: WatchBolusLedger, actions: WatchBolusActions, now: @escaping () -> Date) {
        self.ledger = ledger
        self.actions = actions
        self.now = now
    }

    /// Answers every request exactly once.
    func handle(_ request: WatchBolus.Request, reply: @escaping ([String: Any]) -> Void) async {
        switch request {
        case let .status(n): reply(await status(n: n))
        case let .offer(grams): reply(await offer(grams: grams))
        case let .give(id, grams, centiunits): reply(await give(id: id, grams: grams, centiunits: centiunits))
        case let .outcome(id): reply(outcome(id: id))
        case let .stop(id): reply(await stop(id: id))
        }
    }

    // MARK: - Status and offers

    private func status(n: Int?) async -> [String: Any] {
        let status = await actions.status()
        // Left out for a reading too far in the future, which would otherwise look brand new.
        let age = status.glucoseDate.map { now().timeIntervalSince($0) }.flatMap { $0 < -Self.maxGlucoseLead ? nil : max(0, $0) }
        return WatchBolus.statusReply(
            n: n,
            glucose: status.glucose,
            trend: status.trend.isEmpty ? nil : status.trend,
            age: age.map { Int($0) },
            mmol: status.mmol,
            iob: status.iob.map { ($0 * 100).wholeNumber(.plain) },
            step: status.stepCentiunits ?? 0,
            maxCentiunits: (status.maxBolus * 100).wholeNumber(.down),
            maxGrams: status.maxCarbs.wholeNumber(.down),
            why: reasonNotToDose(status) ?? (dose == nil ? nil : .pumpBusy)
        )
    }

    private func offer(grams: Int) async -> [String: Any] {
        let startedAt = now()
        let dosesBefore = dosesStarted
        let status = await actions.status()
        if let reason = reasonNotToOffer(status, dosesBefore: dosesBefore) { return WatchBolus.noReply(reason) }
        guard let step = status.stepCentiunits else { return WatchBolus.noReply(.noData) }
        guard Decimal(grams) <= status.maxCarbs else { return WatchBolus.noReply(.maxCarbs) }

        let suggestion: Decimal
        switch await actions.suggest(grams) {
        case let .units(units): suggestion = units
        case let .none(reason): return WatchBolus.noReply(reason)
        }

        // If Beta was held up, the figures behind the suggestion are old.
        guard isInTime(since: startedAt) else { return WatchBolus.noReply(.noData) }
        // Again, because time has passed: a dose may have started, or the glucose grown old.
        if let reason = reasonNotToOffer(status, dosesBefore: dosesBefore) { return WatchBolus.noReply(reason) }
        // Not cut to the user's limits: they can lower it on the watch, and `give` checks the dose they confirm.
        let centiunits = max(0, (suggestion * 100).flooredTo(step: step))
        guard let entry = ledger.offer(grams: grams, centiunits: centiunits) else { return WatchBolus.noReply(.saveFailed) }
        return WatchBolus.offerReply(entry)
    }

    private func reasonNotToOffer(_ status: WatchBolusStatus, dosesBefore: Int) -> WatchBolus.Reason? {
        if let reason = reasonNotToDose(status) { return reason }
        // A dose that has come and gone counts too: the suggestion wouldn't know about it.
        return dose != nil || dosesStarted != dosesBefore ? .pumpBusy : nil
    }

    /// What must be true for any offer or dose. Says nothing about our own dose, which `dose` covers.
    private func reasonNotToDose(_ status: WatchBolusStatus) -> WatchBolus.Reason? {
        guard status.allowed else { return .off }
        guard status.glucose != nil, let glucoseDate = status.glucoseDate else { return .noData }
        let age = now().timeIntervalSince(glucoseDate)
        guard age <= Self.maxGlucoseAge, age >= -Self.maxGlucoseLead else { return .oldGlucose }
        guard status.iob != nil else { return .noData }
        guard !status.pumpBusy else { return .pumpBusy }
        guard status.stepCentiunits != nil else { return .noData }
        return nil
    }

    // MARK: - Giving a dose

    private func give(id: String, grams: Int, centiunits: Int) async -> [String: Any] {
        // Taken before the claim, which can be slow, so that the time it takes counts too.
        let startedAt = now()

        switch ledger.claim(id: id, grams: grams, centiunits: centiunits) {
        case .claimed: break
        // The ledger has recorded what became of it, including why it was refused.
        case .expired,
             .notSaved,
             .used: return currentState(id: id)
        // "Not found" makes the watch say "Not sure". An unreadable ledger may hold a dose already given for this offer.
        case .notFound,
             .unreadable: return WatchBolus.notFoundReply(id: id)
        }

        // The offer is used up. There must be no `await` between the claim and setting `dose`.
        guard dose == nil else {
            ledger.finish(id: id, phase: .refused, done: 0, reason: .pumpBusy)
            return currentState(id: id)
        }
        dose = Dose(id: id, centiunits: centiunits)
        dosesStarted += 1

        guard grams > 0 || centiunits > 0 else { return endDose(.refused, reason: .badRequest) }

        // 1. Every check, before anything is saved.
        let status = await actions.status()
        if let reason = reasonNotToDose(status) { return endDose(.refused, reason: reason) }
        guard Decimal(grams) <= status.maxCarbs else { return endDose(.refused, reason: .maxCarbs) }
        guard let step = status.stepCentiunits, centiunits.isMultiple(of: step) else {
            return endDose(.refused, reason: .badRequest)
        }
        dose?.step = step
        let units = Decimal(centiunits) / 100
        // `check` covers this too. A second guard, because this is the limit that matters most.
        guard units <= status.maxBolus.withoutNoise else { return endDose(.refused, reason: .maxBolus) }
        // Not for a dose of 0: any recent bolus at all would fail it, and there is no insulin to check.
        if centiunits > 0, let reason = await actions.check(units) { return endDose(.refused, reason: reason) }
        guard isInTime(since: startedAt) else { return endDose(.refused, reason: .expired) }
        // Again, because the glucose may have passed its age limit during the checks.
        if let reason = reasonNotToDose(status) { return endDose(.refused, reason: reason) }

        // 2. The carbs.
        if grams > 0 {
            do {
                try await actions.saveCarbs(grams)
            } catch {
                return endDose(.refused, reason: .saveFailed)
            }
        }
        guard centiunits > 0 else { return endDose(.carbsOnly) }

        // 3. The insulin. If it isn't given now, the reply must say whether the carbs were saved.
        let notGiven: WatchBolus.Phase = grams > 0 ? .carbsNotBolus : .refused
        guard isInTime(since: startedAt) else { return endDose(notGiven, reason: .expired) }
        dose?.stage = .sent
        switch await actions.enact(units) {
        case .refused: return endDose(notGiven, reason: .pumpBusy)
        case .unknown: return endDose(.unknown)
        case .accepted: break
        }

        dose?.stage = .accepted
        settleIfOver()
        if let dose { ledger.finish(id: id, phase: .delivering, done: dose.done, reason: nil) }
        return currentState(id: id)
    }

    /// Also `false` if the clock was set back, because then there is no telling how long it has been.
    private func isInTime(since start: Date) -> Bool {
        let elapsed = now().timeIntervalSince(start)
        return elapsed >= 0 && elapsed < Self.timeLimit
    }

    // MARK: - Following a dose

    /// Takes each value of the pump's progress, in order. `nil` means the pump is no longer reporting a bolus.
    /// Replies only while the dose is being delivered, and once when it ends.
    func progress(_ fraction: Decimal?, reply: @escaping ([String: Any]) -> Void) async {
        // Before our dose is sent, any progress belongs to another bolus.
        guard var current = dose, current.stage != .preparing else { return }

        if let fraction {
            if current.hasGoneQuiet {
                // A new bolus. If the pump hasn't answered us yet, it is ours, and what came before was another.
                // If it has, ours is the one that ended.
                guard current.stage == .sent else { return }
                current.hasGoneQuiet = false
            }
            current.fraction = fraction
            current.fractionDate = now()
        } else {
            // An idle pump reports nil too, so it only means "ended" once there has been some progress.
            guard current.fraction != nil else { return }
            current.hasGoneQuiet = true
            current.wasRecentWhenQuiet = current.hasRecentProgress(at: now())
        }
        dose = current

        // Until the pump answers, this is only remembered: `give` uses it if the dose is accepted.
        guard current.stage == .accepted else { return }
        settleIfOver()
        reply(currentState(id: current.id))
    }

    /// Records the outcome of an accepted dose once its progress shows that it is over.
    private func settleIfOver() {
        guard let dose else { return }
        if dose.isComplete {
            endDose(.delivered)
        } else if dose.hasGoneQuiet, !dose.isStopping {
            // After a failed stop Beta stops following the pump, which may well carry on.
            endDose(dose.wasRecentWhenQuiet && !dose.stopFailed ? .endedEarly : .unknown)
        }
    }

    private func stop(id: String) async -> [String: Any] {
        // Only a dose the pump has accepted: before that, cancelling could stop some other bolus.
        guard let current = dose, current.id == id, current.stage == .accepted, !current.isStopping else {
            return outcome(id: id)
        }
        dose?.isStopping = true
        let didStop = await actions.cancel()

        // It may have finished by itself meanwhile, and another may even have started.
        guard let latest = dose, latest.id == id else { return currentState(id: id) }
        dose?.isStopping = false
        if didStop {
            endDose(latest.hasRecentProgress(at: now()) ? .stopped : .unknown)
        } else {
            // First, because progress may already have gone quiet as a result of the failed stop.
            dose?.stopFailed = true
            settleIfOver()
        }
        return currentState(id: id)
    }

    /// Records how our dose ended and lets the next one through. The amount given is taken from its progress.
    @discardableResult private func endDose(_ phase: WatchBolus.Phase, reason: WatchBolus.Reason? = nil) -> [String: Any] {
        guard let ended = dose else { return [:] }
        // Progress seen before the pump answered may be another bolus's, so it counts only once ours is accepted.
        let done = ended.stage == .accepted ? ended.done : 0
        ledger.finish(id: ended.id, phase: phase, done: done, reason: reason)
        dose = nil
        return currentState(id: ended.id)
    }

    // MARK: - Reporting an outcome

    private func outcome(id: String) -> [String: Any] {
        // An unused offer is closed first. Otherwise the watch could be told that nothing was given, and then a
        // `give` still on its way could dose.
        if ledger.entry(id)?.phase == .offered {
            ledger.finish(id: id, phase: .refused, done: 0, reason: .expired)
        }
        return currentState(id: id)
    }

    /// The ledger's record, with the latest progress if the dose is being delivered.
    private func currentState(id: String) -> [String: Any] {
        guard var entry = ledger.entry(id) else { return WatchBolus.notFoundReply(id: id) }
        if let dose, dose.id == id, entry.phase == .delivering { entry.doneCentiunits = dose.done }
        return WatchBolus.resultReply(entry) ?? WatchBolus.notFoundReply(id: id)
    }
}

/// The dose under way, held in memory. The ledger on disk only hears when it starts and ends.
private struct Dose {
    enum Stage {
        /// Being checked, and its carbs saved. The pump knows nothing of it.
        case preparing
        /// The pump has been asked and hasn't answered.
        case sent
        case accepted
    }

    let id: String
    let centiunits: Int
    var step = 1
    var stage = Stage.preparing
    /// The latest progress, from 0 to 1. `nil` until there is some.
    var fraction: Decimal?
    /// When `fraction` arrived.
    var fractionDate: Date?
    /// Progress was seen, and then the pump stopped reporting it.
    var hasGoneQuiet = false
    var wasRecentWhenQuiet = false
    var isStopping = false
    var stopFailed = false

    /// Just under 1 counts, because progress comes from a `Double`. The gap is far smaller than any pump's step.
    var isComplete: Bool { (fraction ?? 0) >= Decimal(string: "0.9999")! }

    /// Whether the latest progress is new enough to say how much went in. If it is old, never got past 0, or the clock
    /// was set back, far more may have been given than it shows.
    func hasRecentProgress(at date: Date) -> Bool {
        guard let fraction, let fractionDate, fraction > 0 else { return false }
        let age = date.timeIntervalSince(fractionDate)
        return age >= 0 && age <= 10
    }

    /// The least that has been given, in hundredths of a unit, rounded down to the pump's step.
    var done: Int {
        if isComplete { return centiunits }
        return max(0, (Decimal(centiunits) * (fraction ?? 0)).flooredTo(step: step))
    }
}

private extension WatchBolusStatus {
    /// `nil` if the step isn't a whole number of hundredths, or isn't more than 0. Then no dose can be checked against it.
    var stepCentiunits: Int? {
        let exact = (step * 100).withoutNoise
        let whole = exact.wholeNumber(.down)
        return whole > 0 && Decimal(whole) == exact ? whole : nil
    }
}

private extension Decimal {
    /// Removes the trace of error left when a number came from a `Double`, such as 4.1999999999999 for 4.2.
    /// Without this, rounding down would lose a whole step.
    var withoutNoise: Decimal { rounded(scale: 6) }

    func wholeNumber(_ mode: NSDecimalNumber.RoundingMode) -> Int {
        NSDecimalNumber(decimal: withoutNoise.rounded(scale: 0, roundingMode: mode)).intValue
    }

    /// For hundredths of a unit.
    func flooredTo(step: Int) -> Int {
        let whole = wholeNumber(.down)
        return whole - whole % step
    }
}
