import Foundation

/// The words the Garmin bolus app and Beta use with each other, as small dictionaries.
/// Whole numbers only: doses are hundredths of a unit (`cu`, 4.2 U = 420), carbs are grams (`g`).
/// The same names are used in `Garmin/BolusApp`; change both together.
enum WatchBolus {
    /// How long an offer can be used for, in seconds, by Beta's clock.
    static let offerLifetime = 60
    /// The longest a `give` can be held up on its way, in seconds. After this long without an answer the watch says
    /// "Not sure", and the user may give the bolus by hand, so a later `give` must do nothing.
    /// The same as `ANSWER_LIMIT_MS` in `Garmin/BolusApp/source/Model.mc`; change both together.
    static let longestHoldUp: TimeInterval = 10
    /// How much longer than the offer has existed the watch may say it had it, in seconds. Allows for rounding and for
    /// two clocks running at slightly different speeds.
    static let waitTolerance: TimeInterval = 2

    /// What the watch can ask for.
    enum Request: Equatable {
        /// `n` numbers the ask, so the watch can match the answer to it.
        case status(n: Int?)
        case offer(grams: Int)
        /// `waited` is the whole seconds from when the offer reached the watch to when it sent this. `nil` if missing or
        /// unreadable: the claim then refuses the dose, so the watch still gets an answer.
        case give(id: String, grams: Int, centiunits: Int, waited: Int?)
        case outcome(id: String)
        case stop(id: String)
    }

    /// Why Beta said no. Sent as `why`.
    enum Reason: String, Codable {
        case off
        case oldGlucose
        /// The loop hasn't run lately, so what Beta knows about insulin on board is old.
        case noLoop
        case noData
        case maxCarbs
        case maxBolus
        case maxIOB
        case recentBolus
        case pumpBusy
        /// The pump did not confirm its last command, so a bolus may have been given that Beta doesn't know of.
        case unconfirmed
        case expired
        case used
        case saveFailed
        case badRequest
    }

    /// Where an offer has got to. All but `offered` are sent as `s`.
    enum Phase: String, Codable {
        /// Shown on the watch, not used yet.
        case offered
        case working
        case delivering
        case delivered
        case stopped
        case endedEarly
        case carbsOnly
        case refused
        case carbsNotBolus
        /// Insulin may or may not have been given.
        case unknown
    }

    /// One offer and what became of it.
    struct Entry: Codable, Equatable {
        let id: String
        let grams: Int
        let offeredAt: Date
        /// The suggested dose, then the confirmed dose once the offer is used.
        var centiunits: Int
        /// The least that has been given. More may have gone in since the pump last reported.
        var doneCentiunits: Int
        var phase: Phase
        var reason: Reason?
        /// When the pump answered. Missing if it hasn't, or in a file from before this was kept.
        var answeredAt: Date?
    }

    /// The answer to "may I give this dose?" Only `claimed` means yes.
    enum Claim: Equatable {
        case claimed(Entry)
        case expired
        case used
        case notFound
        /// The offer's use couldn't be written down, so it is closed and nothing will be given.
        case notSaved
        /// Past offers can't be read yet, so there is no telling whether this one has already been used.
        case unreadable
    }
}

// MARK: - Reading messages

extension WatchBolus.Request {
    /// `nil` for anything that isn't exactly one of the known requests. Extra keys are ignored.
    init?(_ message: Any) {
        guard let message = message as? [String: Any], let type = message["t"] as? String else { return nil }
        let id = (message["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let grams = Self.wholeNumber(message["g"])
        let centiunits = Self.wholeNumber(message["cu"])

        switch type {
        case "status":
            // The watch numbers its asks by clock time, so `n` is large.
            // A bad number still gets an answer: asking for status can't do any harm.
            self = .status(n: Self.wholeNumber(message["n"], upTo: Int(Int32.max)))
        case "offer":
            guard let grams else { return nil }
            self = .offer(grams: grams)
        case "give":
            guard let id, let grams, let centiunits else { return nil }
            self = .give(id: id, grams: grams, centiunits: centiunits, waited: Self.wholeNumber(message["w"]))
        case "outcome":
            guard let id else { return nil }
            self = .outcome(id: id)
        case "stop":
            guard let id else { return nil }
            self = .stop(id: id)
        default:
            return nil
        }
    }

    /// Zero or more, and never rounded: a number that isn't whole is refused.
    /// The usual limit is far above any real dose or meal; the user's own limits are checked later.
    private static func wholeNumber(_ value: Any?, upTo limit: Int = 100_000) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        // true and false also arrive as NSNumber, but always as these two shared objects.
        guard number !== NSNumber(value: true), number !== NSNumber(value: false) else { return nil }
        guard let whole = Int(exactly: number.doubleValue), (0 ... limit).contains(whole) else { return nil }
        return whole
    }
}

// MARK: - Building replies

extension WatchBolus {
    /// `why` is the reason dosing isn't allowed right now, `nil` if it is. Values Beta doesn't have are left out.
    /// `n` is the number the watch sent with its ask.
    static func statusReply(
        n: Int?,
        glucose: Int?,
        trend: String?,
        age: Int?,
        mmol: Bool,
        iob: Int?,
        step: Int,
        maxCentiunits: Int,
        maxGrams: Int,
        why: Reason?
    ) -> [String: Any] {
        var reply: [String: Any] = [
            "t": "status", "mmol": mmol ? 1 : 0, "step": step, "maxcu": maxCentiunits, "maxg": maxGrams,
            "ok": why == nil ? 1 : 0
        ]
        if let n { reply["n"] = n }
        if let glucose { reply["bg"] = glucose }
        if let trend { reply["trend"] = trend }
        if let age { reply["age"] = age }
        if let iob { reply["iob"] = iob }
        if let why { reply["why"] = why.rawValue }
        return reply
    }

    static func offerReply(_ entry: Entry) -> [String: Any] {
        ["t": "offer", "id": entry.id, "g": entry.grams, "cu": entry.centiunits, "ttl": offerLifetime]
    }

    /// The answer when no offer can be made.
    static func noReply(_ why: Reason) -> [String: Any] {
        ["t": "no", "why": why.rawValue]
    }

    /// `nil` for an offer that hasn't been used: it has no result, and could still be used.
    /// `done` is the least that was given, not an exact amount, unless the dose was delivered in full.
    static func resultReply(_ entry: Entry) -> [String: Any]? {
        guard entry.phase != .offered else { return nil }
        var reply: [String: Any] = [
            "t": "result", "id": entry.id, "s": entry.phase.rawValue, "g": entry.grams, "cu": entry.centiunits,
            "done": entry.doneCentiunits
        ]
        if let reason = entry.reason { reply["why"] = reason.rawValue }
        return reply
    }

    static func notFoundReply(id: String) -> [String: Any] {
        ["t": "result", "id": id, "s": "notFound"]
    }
}
