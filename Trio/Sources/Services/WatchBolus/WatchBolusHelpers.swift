import Foundation

// The parts of the wiring in `WatchBolusLive.swift` that need no pump or storage, kept apart so they can be tested.

// MARK: - The pump's step

extension WatchBolus {
    /// Max bolus, or the pump's largest bolus if that is smaller. Max bolus alone if the pump's volumes aren't known.
    static func largestDose(volumes: [Double], maxBolus: Decimal) -> Decimal {
        guard let pumpLimit = volumes.filter(isPossible).max() else { return maxBolus }
        return min(maxBolus, BolusOffer.cleaned(Decimal(pumpLimit)))
    }

    /// The smallest step, in units, that lands on a volume the pump can give for every dose up to `largestDose`.
    /// Some pumps use bigger steps for bigger doses. 0 if there is no such step, and then every dose is refused.
    static func step(volumes: [Double], maxBolus: Decimal) -> Decimal {
        // Only the volumes that are a whole number of hundredths, allowing for the error a `Double` carries.
        let supported = Set(volumes.filter(isPossible).compactMap { volume -> Int? in
            let hundredths = (volume * 100).rounded()
            return abs(volume * 100 - hundredths) < 0.000001 ? Int(hundredths) : nil
        })
        let limit = largestDose(volumes: volumes, maxBolus: maxBolus)
        let largest = NSDecimalNumber(decimal: (limit * 100).rounded(scale: 0, roundingMode: .down)).intValue
        let step = supported.sorted().first { step in
            step <= largest && stride(from: step, through: largest, by: step).allSatisfy(supported.contains)
        }
        return Decimal(step ?? 0) / 100
    }

    /// Leaves out anything that isn't a real amount, such as infinity.
    private static func isPossible(_ volume: Double) -> Bool { volume > 0 && volume < 1000 }
}

// MARK: - Translating Beta's answers

extension WatchBolus.Reason {
    init(_ reason: BolusOffer.Reason) {
        switch reason {
        case .off: self = .off
        case .oldGlucose: self = .oldGlucose
        case .noLoop: self = .noLoop
        case .pumpBusy: self = .pumpBusy
        case .recentBolus: self = .recentBolus
        case .maxIOB: self = .maxIOB
        case .maxBolus: self = .maxBolus
        case .unconfirmed: self = .unconfirmed
        // "Not needed" is for a dose of 0, so it can't be the answer to a dose the user asked for.
        case .noData,
             .notNeeded,
             .notReady: self = .noData
        }
    }
}

extension WatchBolusSuggestion {
    init(_ offer: BolusOffer) {
        switch offer {
        case let .dose(units): self = .units(units)
        case .none(.notNeeded): self = .units(0)
        case let .none(reason): self = .none(WatchBolus.Reason(reason))
        }
    }
}

extension WatchBolusEnact {
    init(_ result: BolusResult) {
        switch result {
        case .started: self = .accepted
        case .unknown: self = .unknown
        case .tooLate: self = .refused(.expired)
        // The result carries only the text of its reason.
        case .notGiven(BolusOffer.Reason.recentBolus.text): self = .refused(.recentBolus)
        case .notGiven: self = .refused(.pumpBusy)
        }
    }
}

// MARK: - Finding a dose in the pump's history

extension WatchBolus {
    /// A bolus as Beta's pump history has it.
    struct HistoryBolus {
        var date: Date
        /// What the pump was asked for, in units.
        var programmed: Decimal?
        /// What it delivered.
        var amount: Decimal?
        var isSMB: Bool
        var isExternal: Bool
        /// The pump may still change it.
        var isMutable: Bool
    }

    /// When the pump can have started a dose: from its offer until the pump answered, give or take 5 s because clocks
    /// differ a little. A bolus after that is another one. If Beta restarted before there was an answer, 2 minutes
    /// covers the offer's 60 s, the service's 25 s and a slow pump.
    static func historyWindow(for entry: Entry) -> ClosedRange<Date> {
        let start = entry.offeredAt.addingTimeInterval(-5)
        let end = entry.answeredAt?.addingTimeInterval(5) ?? entry.offeredAt.addingTimeInterval(120)
        // The clock may have been set back in between, and a range that ends before it starts would crash.
        return start ... max(start, end)
    }

    /// The hundredths of a unit delivered for this dose, or `nil` unless exactly one finished bolus can be it.
    static func given(for entry: Entry, in boluses: [HistoryBolus]) -> Int? {
        let window = historyWindow(for: entry)
        let matches = boluses.filter { bolus in
            guard let programmed = bolus.programmed else { return false }
            return !bolus.isSMB && !bolus.isExternal && !bolus.isMutable && window.contains(bolus.date)
                && BolusOffer.cleaned(programmed) * 100 == Decimal(entry.centiunits)
        }
        guard matches.count == 1, let amount = matches[0].amount else { return nil }
        // Rounded down, because the watch is told the least that was given.
        let hundredths = (BolusOffer.cleaned(amount) * 100).rounded(scale: 0, roundingMode: .down)
        return NSDecimalNumber(decimal: hundredths).intValue
    }
}

/// Remembers when the pump last said it can't be sure what it delivered. Some pumps then report the whole dose as
/// given, which is only an assumption, so their history can't be believed for any dose offered before that.
final class WatchBolusUncertainty: @unchecked Sendable {
    private let lock = NSLock()
    private var lastUncertain: Date?

    func note(at date: Date) { lock.withLock { lastUncertain = date } }

    func covers(_ entry: WatchBolus.Entry) -> Bool {
        lock.withLock { lastUncertain.map { $0 >= entry.offeredAt } ?? false }
    }
}

// MARK: - Waiting for callbacks

extension WatchBolus {
    /// Runs `ask` and returns the first answer it gives, without waiting for `ask` to return: Beta's pump calls answer
    /// long before they do. If `ask` returns without having answered, that means `fallback`.
    static func firstAnswer<Answer>(
        ifNone fallback: Answer,
        from ask: @escaping (_ answer: @escaping (Answer) -> Void) async -> Void
    ) async -> Answer {
        await withCheckedContinuation { continuation in
            let waiter = Waiter(continuation)
            Task {
                await ask { waiter.answer($0) }
                waiter.answer(fallback)
            }
        }
    }

    /// Passes on one answer and ignores the rest. Resuming a continuation twice would crash.
    private final class Waiter<Answer>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Answer, Never>?

        init(_ continuation: CheckedContinuation<Answer, Never>) { self.continuation = continuation }

        func answer(_ answer: Answer) {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: answer)
        }
    }
}

// MARK: - Progress

/// Hands on the pump's progress one value at a time, in the order it came. A new `Task` per value could mix them up.
final class WatchBolusProgressQueue {
    private enum Item {
        case progress(Decimal?)
        case marker(CheckedContinuation<Void, Never>)
    }

    private let items: AsyncStream<Item>
    private let input: AsyncStream<Item>.Continuation

    init() { (items, input) = AsyncStream.makeStream(of: Item.self) }

    func add(_ fraction: Decimal?) { input.yield(.progress(fraction)) }

    /// Returns once everything added so far has been handled.
    func waitUntilHandled() async {
        await withCheckedContinuation { _ = input.yield(.marker($0)) }
    }

    /// Call once.
    func start(_ handle: @escaping (Decimal?) async -> Void) {
        Task { [items] in
            for await item in items {
                switch item {
                case let .progress(fraction): await handle(fraction)
                case let .marker(waiting): waiting.resume()
                }
            }
        }
    }
}

/// Keeps "delivering" replies from crowding the slow link to the watch. How a dose ended always goes out.
struct WatchBolusReplyLimit {
    private static let interval: TimeInterval = 2
    private var lastSent = Date.distantPast

    static func isDelivering(_ reply: [String: Any]) -> Bool {
        reply["s"] as? String == WatchBolus.Phase.delivering.rawValue
    }

    mutating func allows(_ reply: [String: Any], at date: Date) -> Bool {
        guard Self.isDelivering(reply) else { return true }
        let elapsed = date.timeIntervalSince(lastSent)
        // Less than 0 means the clock was set back.
        guard elapsed < 0 || elapsed >= Self.interval else { return false }
        lastSent = date
        return true
    }
}
