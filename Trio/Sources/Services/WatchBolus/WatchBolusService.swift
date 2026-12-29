import Foundation

/// What Beta knows right now. Figures it doesn't have are `nil`, never a guess.
struct WatchBolusStatus {
    /// mg/dL.
    var glucose: Int?
    var glucoseDate: Date?
    var trend: String
    var mmol: Bool
    var iob: Decimal?
    /// When the loop last finished. `iob` is only as new as this.
    var loopDate: Date
    /// The smallest change in dose the pump can give. It must be a whole number of hundredths of a unit.
    var step: Decimal
    var maxBolus: Decimal
    var maxCarbs: Decimal
    /// The user's setting that lets a bolus be given from outside the app.
    var allowed: Bool
    var pumpBusy: Bool
}

/// The pump's answer to a dose. `refused` only if it is certain that nothing was sent.
enum WatchBolusEnact: Equatable { case accepted, refused(WatchBolus.Reason), unknown }

/// Beta's suggested dose, or why it couldn't work one out. A real suggestion of 0 is `units(0)`.
enum WatchBolusSuggestion: Equatable { case units(Decimal), none(WatchBolus.Reason) }

/// Everything the service needs from the rest of Beta, so that the rules can be tested without a pump.
struct WatchBolusActions {
    var status: () async -> WatchBolusStatus
    var suggest: (_ grams: Int) async -> WatchBolusSuggestion
    /// The safety checks on a dose. `nil` means it passed.
    var check: (_ units: Decimal) async -> WatchBolus.Reason?
    var saveCarbs: (_ grams: Int) async throws -> Void
    /// `mayStart` must be asked immediately before the pump command, with nothing awaited in between. If it says no,
    /// nothing is sent.
    var enact: (_ units: Decimal, _ mayStart: @escaping () -> Bool) async -> WatchBolusEnact
    /// `true` only if the pump confirmed it stopped.
    var cancel: () async -> Bool
    /// How much of this dose the pump's history says was delivered, in hundredths of a unit. `nil` if it can't tell.
    var finishedDose: (_ entry: WatchBolus.Entry) async -> Int?
    var pumpIsBolusing: () -> Bool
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
    /// Just after accepting a dose, the pump may not say yet that it is bolusing.
    private static let settlingIn: TimeInterval = 15
    /// How long the pump must have been idle before a dose that shows no progress counts as over.
    private static let idleTime: TimeInterval = 10
    /// The pump says it is idle before Beta has stored what it delivered, so the history is asked for about 10 s.
    private static let historyLooks = 6
    private static let historyPause: TimeInterval = 2

    private let ledger: WatchBolusLedger
    private let actions: WatchBolusActions
    private let now: () -> Date
    /// Waits this many seconds. Tests pass their own, so that they don't really wait.
    private let pause: (TimeInterval) async -> Void

    /// The one dose under way, from using up its offer until its outcome is recorded.
    private var dose: Dose?
    /// Lets an offer notice that a dose was started while its suggestion was being worked out.
    private var dosesStarted = 0

    init(
        ledger: WatchBolusLedger,
        actions: WatchBolusActions,
        now: @escaping () -> Date,
        pause: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.ledger = ledger
        self.actions = actions
        self.now = now
        self.pause = pause
    }

    /// Answers every request exactly once.
    func handle(_ request: WatchBolus.Request, reply: @escaping ([String: Any]) -> Void) async {
        switch request {
        case let .status(n): reply(await status(n: n))
        case let .offer(grams): reply(await offer(grams: grams))
        case let .give(id, grams, centiunits, waited):
            reply(await give(id: id, grams: grams, centiunits: centiunits, waited: waited))
        case let .outcome(id): reply(await outcome(id: id))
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
            // Left out when the loop is old, so that an old figure never looks current.
            iob: hasRecentLoop(status) ? status.iob.map { ($0 * 100).wholeNumber(.plain) } : nil,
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
        guard hasRecentLoop(status) else { return .noLoop }
        guard status.iob != nil else { return .noData }
        guard !status.pumpBusy else { return .pumpBusy }
        guard status.stepCentiunits != nil else { return .noData }
        return nil
    }

    private func hasRecentLoop(_ status: WatchBolusStatus) -> Bool {
        let age = now().timeIntervalSince(status.loopDate)
        return age <= BolusOffer.maxLoopAge && age >= -BolusOffer.maxClockDrift
    }

    // MARK: - Giving a dose

    private func give(id: String, grams: Int, centiunits: Int, waited: Int?) async -> [String: Any] {
        // Taken before the claim, which can be slow, so that the time it takes counts too.
        let startedAt = now()

        switch ledger.claim(id: id, grams: grams, centiunits: centiunits, waited: waited) {
        case .claimed: break
        // The ledger has recorded what became of it, including why it was refused.
        case .expired,
             .notSaved: return currentState(id: id)
        case .used: return await outcome(id: id)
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
        // Asked once more by the pump code, at the last moment. It can't wait for this actor, so it gets its own copy.
        let mayStart = { [now] in Self.isInTime(since: startedAt, at: now()) }
        let answer = await actions.enact(units, mayStart)
        let answeredAt = now()
        switch answer {
        case let .refused(reason): return endDose(notGiven, reason: reason)
        case .unknown: return endDose(.unknown, answeredAt: answeredAt)
        case .accepted: break
        }

        dose?.stage = .accepted
        dose?.acceptedAt = answeredAt
        // Written before anything is awaited, so that the record says the pump has it.
        ledger.finish(id: id, phase: .delivering, done: dose?.done ?? 0, reason: nil, answeredAt: answeredAt)
        await settleIfOver()
        return currentState(id: id)
    }

    /// Also `false` if the clock was set back, because then there is no telling how long it has been.
    private static func isInTime(since start: Date, at date: Date) -> Bool {
        let elapsed = date.timeIntervalSince(start)
        return elapsed >= 0 && elapsed < timeLimit
    }

    private func isInTime(since start: Date) -> Bool { Self.isInTime(since: start, at: now()) }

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
            } else if current.stage == .accepted, fraction < current.fraction ?? 0 {
                // A dose only ever moves forward, so this is another bolus. Ours is over, and is settled once the pump
                // is idle.
                current.isAnotherBolus = true
            }
            guard !current.isAnotherBolus else {
                dose = current
                return
            }
            current.fraction = fraction
            current.fractionDate = now()
        } else {
            // An idle pump reports nil too, so it only means "ended" once there has been some progress. Repeats of it
            // say nothing new.
            guard current.fraction != nil, !current.hasGoneQuiet else { return }
            current.hasGoneQuiet = true
        }
        dose = current

        // Until the pump answers, this is only remembered: `give` uses it if the dose is accepted.
        guard current.stage == .accepted else { return }
        await settleIfOver()
        reply(currentState(id: current.id))
    }

    /// Looks at the pump itself, for a dose whose progress never came or stopped coming. Call it every few seconds
    /// after a `give`. Replies only if this look settles the dose. `false` once the dose is no longer under way.
    func checkOnDose(
        id: String,
        reply: @escaping ([String: Any]) -> Void
    ) async -> Bool {
        guard var current = dose, current.id == id, current.stage == .accepted else { return false }
        // Something else is about to settle it.
        guard !current.isStopping, !current.isSettling else { return true }

        let date = now()
        // If the clock was set back, start counting again. Otherwise the dose could stay unsettled for hours.
        if current.acceptedAt > date { current.acceptedAt = date }
        if let idleSince = current.idleSince, idleSince > date { current.idleSince = nil }

        if actions.pumpIsBolusing() {
            current.idleSince = nil
        } else if current.idleSince == nil, date.timeIntervalSince(current.acceptedAt) >= Self.settlingIn {
            current.idleSince = date
        }
        dose = current

        guard let idleSince = current.idleSince, date.timeIntervalSince(idleSince) >= Self.idleTime else { return true }
        if await settle() { reply(currentState(id: id)) }
        return false
    }

    /// Records the outcome of an accepted dose once its progress shows that it is over.
    private func settleIfOver() async {
        guard let current = dose else { return }
        if current.isComplete {
            endDose(.delivered)
        } else if current.hasGoneQuiet, !current.isStopping, !current.isSettling {
            guard !actions.pumpIsBolusing() else {
                // Beta only stopped following it, as it does after a failed stop. It can still be stopped, its progress
                // may go on, and `checkOnDose` sees when it is over.
                dose?.hasGoneQuiet = false
                return
            }
            await settle()
        }
    }

    /// Records the outcome of a dose that is over without having been seen to finish. Only the pump's history can say
    /// how much went in: progress stops whenever iOS suspends Beta, and some pumps only estimate it.
    /// `false` if the dose was settled some other way meanwhile.
    @discardableResult private func settle() async -> Bool {
        guard let id = dose?.id else { return false }
        dose?.isSettling = true
        let given = await waitForHistory(id: id)
        // It may have been seen to finish while waiting, and another may even have started.
        guard let latest = dose, latest.id == id else { return false }
        if let given {
            endDose(given >= latest.centiunits ? .delivered : .endedEarly, given: given)
        } else {
            endDose(.unknown)
        }
        return true
    }

    /// Asks the pump's history about the dose under way until it answers, for about 10 seconds. Gives up early if the
    /// dose is settled some other way.
    private func waitForHistory(id: String) async -> Int? {
        for look in 1 ... Self.historyLooks {
            if let given = await givenByHistory(id: id) { return given }
            guard look < Self.historyLooks, dose?.id == id else { return nil }
            await pause(Self.historyPause)
            guard dose?.id == id else { return nil }
        }
        return nil
    }

    /// `nil` if the history can't tell. That includes an amount of 0, which must never be read as "not given".
    private func givenByHistory(id: String) async -> Int? {
        guard let entry = ledger.entry(id), entry.centiunits > 0 else { return nil }
        guard let given = await actions.finishedDose(entry), given > 0 else { return nil }
        return given
    }

    private func stop(id: String) async -> [String: Any] {
        // Only a dose the pump has accepted: before that, cancelling could stop some other bolus.
        guard let current = dose, current.id == id, current.stage == .accepted, !current.isStopping, !current.isSettling else {
            return await outcome(id: id)
        }
        dose?.isStopping = true
        let didStop = await actions.cancel()

        // It may have finished by itself meanwhile, and another may even have started.
        guard let stopped = dose, stopped.id == id else { return currentState(id: id) }
        guard didStop else {
            dose?.isStopping = false
            // Its progress may have gone quiet meanwhile.
            await settleIfOver()
            return currentState(id: id)
        }

        // Judged now, because asking the history takes time. `isStopping` stays set until the stop is recorded.
        let wasRecent = stopped.hasRecentProgress(at: now())
        let given = await waitForHistory(id: id)
        guard let latest = dose, latest.id == id else { return currentState(id: id) }
        if let given {
            return endDose(given >= latest.centiunits ? .delivered : .stopped, given: given)
        }
        return endDose(wasRecent ? .stopped : .unknown)
    }

    /// Records how our dose ended and lets the next one through. `given` is what the pump's history says went in;
    /// without it, the amount is taken from the dose's progress.
    @discardableResult private func endDose(
        _ phase: WatchBolus.Phase,
        reason: WatchBolus.Reason? = nil,
        given: Int? = nil,
        answeredAt: Date? = nil
    ) -> [String: Any] {
        guard let ended = dose else { return [:] }
        // Progress seen before the pump answered may be another bolus's, so it counts only once ours is accepted.
        let done = given ?? (ended.stage == .accepted ? ended.done : 0)
        ledger.finish(id: ended.id, phase: phase, done: done, reason: reason, answeredAt: answeredAt)
        dose = nil
        return currentState(id: ended.id)
    }

    // MARK: - Reporting an outcome

    private func outcome(id: String) async -> [String: Any] {
        // An unused offer is closed first. Otherwise the watch could be told that nothing was given, and then a
        // `give` still on its way could dose.
        if ledger.entry(id)?.phase == .offered {
            ledger.finish(id: id, phase: .refused, done: 0, reason: .expired)
        }
        // The pump may have reported the dose since. If two asks get here together, the ledger keeps the first answer.
        if let entry = ledger.entry(id), entry.phase == .unknown, let given = await givenByHistory(id: id) {
            ledger.finish(id: id, phase: given >= entry.centiunits ? .delivered : .endedEarly, done: given, reason: nil)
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
    /// The progress coming in belongs to a bolus after ours.
    var isAnotherBolus = false
    var isStopping = false
    /// It is over, and the pump's history is being asked how it ended.
    var isSettling = false
    var acceptedAt = Date.distantPast
    /// When the pump was first seen idle, with no bolus seen since.
    var idleSince: Date?

    /// Just under 1 counts, because progress comes from a `Double`. The gap is far smaller than any pump's step.
    var isComplete: Bool { (fraction ?? 0) >= Decimal(string: "0.9999")! }

    /// Whether the latest progress is new enough to say how much went in. If it is old, never got past 0, or the clock
    /// was set back, far more may have been given than it shows.
    func hasRecentProgress(at date: Date) -> Bool {
        guard !isAnotherBolus, let fraction, let fractionDate, fraction > 0 else { return false }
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
