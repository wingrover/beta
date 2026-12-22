import Foundation
import Testing

@testable import Trio

private let allReasons: [BolusOffer.Reason] = [
    .off, .oldGlucose, .noLoop, .noData, .pumpBusy, .recentBolus, .maxIOB, .maxBolus, .notNeeded, .notReady,
    .unconfirmed
]

private let trickyDoses = ["0.05", "2.9", "3.1", "3.15", "30"]

@Suite("Bolus offer: deciding") struct BolusOfferDecideTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func good() -> BolusOffer.Inputs {
        BolusOffer.Inputs(
            allowed: true, glucoseDate: now, loopDate: now, iobKnown: true,
            pumpRefusal: nil, bolusSinceLoop: false, recommended: 3.1
        )
    }

    private func decide(_ change: (inout BolusOffer.Inputs) -> Void) -> BolusOffer {
        var inputs = good()
        change(&inputs)
        return BolusOffer.decide(inputs, now: now)
    }

    @Test("With every check passing, the recommendation is offered unchanged") func offers() {
        #expect(decide { _ in } == .dose(3.1))
        #expect(decide { $0.recommended = 0.05 } == .dose(0.05))
    }

    @Test("The first failing check gives the reason, in a fixed order") func order() {
        // Everything fails at first; each step mends the check just reported, so the next one must show.
        var inputs = BolusOffer.Inputs(
            allowed: false, glucoseDate: nil, loopDate: .distantPast, iobKnown: false,
            pumpRefusal: .pumpBusy, bolusSinceLoop: true, recommended: 0
        )
        #expect(BolusOffer.decide(inputs, now: now) == .none(.off))
        inputs.allowed = true
        #expect(BolusOffer.decide(inputs, now: now) == .none(.oldGlucose))
        inputs.glucoseDate = now
        #expect(BolusOffer.decide(inputs, now: now) == .none(.noLoop))
        inputs.loopDate = now
        #expect(BolusOffer.decide(inputs, now: now) == .none(.noData))
        inputs.iobKnown = true
        #expect(BolusOffer.decide(inputs, now: now) == .none(.pumpBusy))
        inputs.pumpRefusal = nil
        #expect(BolusOffer.decide(inputs, now: now) == .none(.recentBolus))
        inputs.bolusSinceLoop = false
        #expect(BolusOffer.decide(inputs, now: now) == .none(.notNeeded))
        inputs.recommended = 1
        #expect(BolusOffer.decide(inputs, now: now) == .dose(1))
    }

    @Test("Glucose may be 10 minutes old, and not from the future") func glucoseAge() {
        #expect(decide { $0.glucoseDate = now.addingTimeInterval(-600) } == .dose(3.1))
        #expect(decide { $0.glucoseDate = now.addingTimeInterval(-601) } == .none(.oldGlucose))
        #expect(decide { $0.glucoseDate = now.addingTimeInterval(60) } == .dose(3.1))
        #expect(decide { $0.glucoseDate = now.addingTimeInterval(61) } == .none(.oldGlucose))
    }

    @Test("The last loop may be 15 minutes old, and not from the future") func loopAge() {
        #expect(decide { $0.loopDate = now.addingTimeInterval(-900) } == .dose(3.1))
        #expect(decide { $0.loopDate = now.addingTimeInterval(-901) } == .none(.noLoop))
        #expect(decide { $0.loopDate = now.addingTimeInterval(61) } == .none(.noLoop))
    }

    @Test("Nothing recommended means nothing offered") func notNeeded() {
        #expect(decide { $0.recommended = 0 } == .none(.notNeeded))
        #expect(decide { $0.recommended = -1 } == .none(.notNeeded))
        #expect(decide { $0.recommended = .nan } == .none(.notNeeded))
    }

    @Test("Every reason has its own text") func texts() {
        #expect(Set(allReasons.map(\.text)).count == allReasons.count)
        #expect(allReasons.allSatisfy { !$0.text.isEmpty })
    }

    // A dose that came back from storage slightly different would never match the fresh one.
    @Test("Doses survive storage exactly") func roundTrip() throws {
        var doses: [Int: BolusOffer] = [:]
        for step in 1 ... 1200 { doses[step] = .dose(Decimal(step) * Decimal(string: "0.025")!) }
        for (index, reason) in allReasons.enumerated() { doses[-index - 1] = BolusOffer.none(reason) }
        let decoded = try JSONDecoder().decode([Int: BolusOffer].self, from: JSONEncoder().encode(doses))
        #expect(decoded == doses)
    }

    // As a JSON number, some iOS versions read a dose back through Double and change its last digits.
    @Test("Every stored dose is written as plain text", arguments: trickyDoses) func storedAsText(text: String) throws {
        let units = try #require(Decimal(string: text))
        let now = Date(timeIntervalSinceReferenceDate: 0)
        func json(_ value: some Encodable) throws -> String {
            String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        }
        let offer = BolusOffer.dose(units)
        let saving = CarbWidget.Saving(id: "a", grams: 30, startedAt: now, units: units)
        let outcomes = [
            CarbWidget.Outcome.bolused(grams: 30, units: units, at: now), .bolusUnknown(grams: 30, units: units, at: now)
        ]
        #expect(try json(offer) == "{\"dose\":\"\(text)\"}")
        #expect(try json(saving).contains("\"units\":\"\(text)\""))
        for outcome in outcomes {
            #expect(try json(outcome).contains("\"units\":\"\(text)\""))
            #expect(try JSONDecoder().decode(CarbWidget.Outcome.self, from: JSONEncoder().encode(outcome)) == outcome)
        }
        #expect(try JSONDecoder().decode(BolusOffer.self, from: JSONEncoder().encode(offer)) == offer)
        #expect(try JSONDecoder().decode(CarbWidget.Saving.self, from: JSONEncoder().encode(saving)) == saving)
    }

    @Test("A stored dose that is not a plain number is refused, not guessed at", arguments: ["3,15", "3.1x", "", "NaN", "03.1"])
    func damagedDose(text: String) {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(BolusOffer.self, from: Data("{\"dose\":\"\(text)\"}".utf8))
        }
    }

    @Test("Only the noise from Double is removed from a dose") func cleaned() throws {
        #expect(BolusOffer.cleaned(try #require(Decimal(string: "3.1499999999999995904"))) == Decimal(string: "3.15"))
        #expect(BolusOffer.cleaned(try #require(Decimal(string: "0.0500000000000000027"))) == Decimal(string: "0.05"))
        for text in trickyDoses + ["0.025", "1.375"] {
            let units = try #require(Decimal(string: text))
            #expect(BolusOffer.cleaned(units) == units)
        }
    }

    @Test("Only a dose the pump delivers exactly may be sent") func deliverable() throws {
        // As the pump drivers do it: the largest supported volume not above the request.
        func pump(_ units: Double) -> Double { (1 ... 600).map { Double($0) / 20 }.last { $0 <= units } ?? 0 }
        for text in trickyDoses {
            #expect(BolusOffer.deliverable(try #require(Decimal(string: text)), rounding: pump) == Double(text))
        }
        for text in ["3.12", "0.01", "0", "-1", "31"] {
            #expect(BolusOffer.deliverable(try #require(Decimal(string: text)), rounding: pump) == nil)
        }
    }
}

@Suite("Bolus offer: insulin the calculator has not counted") struct BolusOfferMissedBolusTests {
    private let determined = Date(timeIntervalSince1970: 1_800_000_000)

    private func missed(_ seconds: TimeInterval, isSMB: Bool, now: TimeInterval) -> Bool {
        let bolus = BolusOffer.PastBolus(date: determined.addingTimeInterval(seconds), units: 0.1, isSMB: isSMB)
        return BolusOffer.hasMissedBolus(
            [bolus], determinedAt: determined, weighedSince: determined.addingTimeInterval(now - 360)
        )
    }

    // The loop works out insulin on board, then gives its small bolus. Refusing that would refuse after most loops.
    @Test("The loop's own small bolus is left to the recent-bolus check while that still counts it") func smb() {
        #expect(!missed(10, isSMB: true, now: 60))
        #expect(!missed(10, isSMB: true, now: 369))
        #expect(missed(10, isSMB: true, now: 370), "If later loops fail, nothing else would count it")
    }

    @Test("Any other bolus since the calculator's figures is missed, however small or old") func manual() {
        #expect(missed(10, isSMB: false, now: 60))
        #expect(missed(10, isSMB: false, now: 800))
    }

    @Test("A bolus just before the figures may not have reached them yet") func margin() {
        #expect(missed(-599, isSMB: false, now: 60), "A bolus given by hand can reach the history minutes late")
        #expect(!missed(-600, isSMB: false, now: 60))
        #expect(missed(-59, isSMB: true, now: 400))
        #expect(!missed(-60, isSMB: true, now: 400))
        #expect(!missed(-290, isSMB: true, now: 100), "The last loop's small bolus is counted")
    }

    @Test("No boluses, none missed") func none() {
        #expect(!BolusOffer.hasMissedBolus([], determinedAt: determined, weighedSince: determined))
    }
}

@Suite("Bolus offer: past boluses over time") struct BolusOfferHistoryTests {
    private let determined = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { determined.addingTimeInterval(seconds) }
    private func bolus(_ seconds: TimeInterval, _ units: Decimal, isSMB: Bool = true) -> BolusOffer.PastBolus {
        BolusOffer.PastBolus(date: at(seconds), units: units, isSMB: isSMB)
    }

    @Test("Each bolus leaves the 6 minutes in turn, and the block ends when under 20% is left") func leavesInTurn() {
        let history = BolusOffer.History(
            determinedAt: determined, boluses: [bolus(-290, 0.3), bolus(-200, 0.3), bolus(-100, 0.3)]
        )
        #expect(history.blocks(3, at: at(69)))
        #expect(history.blocks(3, at: at(70)), "0.6 U is exactly 20% of 3 U, which still blocks")
        #expect(history.blocks(3, at: at(159)))
        #expect(!history.blocks(3, at: at(160)))
        #expect(!history.blocks(4.6, at: at(0)), "A larger dose is not blocked by the same boluses")
        #expect(!history.blocks(4.6, at: at(300)))
    }

    // The evaluator needs Core Data's file, so LinuxTests skips this one.
    #if canImport(CoreData)
        @Test("The widget's copy of the recent-bolus rule matches the validator's") func sameRule() {
            #expect(BolusOffer.recentWindow == TimeInterval(BolusSafetyEvaluator.recentBolusWindowMinutes * 60))
            #expect(BolusOffer.recentThreshold == BolusSafetyEvaluator.recentBolusThreshold)
        }
    #endif

    @Test("A block does not end by itself for a bolus the calculator has not counted") func uncountedStays() {
        let history = BolusOffer.History(determinedAt: determined, boluses: [bolus(10, 1)])
        #expect(history.blocks(3, at: at(20)))
        #expect(history.blocks(3, at: at(370)))
        #expect(history.blocks(3, at: at(2000)))
    }

    @Test("A tap decides from the stored boluses at that moment") func tap() throws {
        var snapshot = CarbWidget.Snapshot(
            reading: nil, units: "mg/dL", high: 180, low: 70, target: 100, colorScheme: "staticColor", maxCarbs: 250
        )
        #expect(snapshot.offer(grams: 30, at: at(0)) == nil)
        snapshot.doses = [30: .dose(3), 45: BolusOffer.none(.maxIOB)]
        #expect(snapshot.offer(grams: 30, at: at(0)) == nil, "Without the boluses a dose cannot be judged")
        snapshot.history = BolusOffer.History(determinedAt: determined, boluses: [bolus(-100, 0.65)])
        let stored = try JSONDecoder().decode(CarbWidget.Snapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(stored == snapshot)
        #expect(stored.offer(grams: 30, at: at(259)) == BolusOffer.none(.recentBolus))
        #expect(stored.offer(grams: 30, at: at(260)) == .dose(3))
        #expect(stored.offer(grams: 45, at: at(0)) == BolusOffer.none(.maxIOB))
        #expect(stored.offer(grams: 15, at: at(0)) == nil)
    }

    // The loop saves its figures, then the pump spends seconds on the small bolus. Nothing recalculates afterwards.
    @Test("In closed loop with a small bolus every 5 minutes, a 3 U offer stays available") func closedLoop() {
        var boluses: [BolusOffer.PastBolus] = [bolus(-290, 0.1)]
        for loop in 0 ... 2 {
            let start = TimeInterval(loop * 300)
            boluses.append(bolus(start + 5, 0.1))
            // The first recalculation, while the pump is still giving the small bolus.
            let delivering = BolusOffer.PumpState(isBolusing: true, isSuspended: false, isUncertain: false)
            let offer = BolusOffer.decide(
                BolusOffer.Inputs(
                    allowed: true, glucoseDate: at(start - 5), loopDate: at(start - 290), iobKnown: true,
                    pumpRefusal: BolusOffer.refusal(delivering, ahead: true), bolusSinceLoop: false, recommended: 3
                ),
                now: at(start + 6)
            )
            var snapshot = CarbWidget.Snapshot(
                reading: nil, units: "mg/dL", high: 180, low: 70, target: 100, colorScheme: "staticColor", maxCarbs: 250
            )
            snapshot.doses = [30: offer]
            snapshot.history = BolusOffer.History(determinedAt: at(start), boluses: boluses)
            for second in stride(from: start + 6, through: start + 306, by: 1) {
                #expect(snapshot.offer(grams: 30, at: at(second)) == .dose(3), "\(second) s")
            }
        }
    }
}

@Suite("Bolus offer: the pump") struct BolusOfferPumpTests {
    private func refusal(bolusing: Bool = false, suspended: Bool = false, uncertain: Bool = false, ahead: Bool)
        -> BolusOffer.Reason?
    {
        BolusOffer.refusal(
            BolusOffer.PumpState(isBolusing: bolusing, isSuspended: suspended, isUncertain: uncertain), ahead: ahead
        )
    }

    @Test("Only a bolus in progress is overlooked, and only when working ahead") func pumpRule() {
        for ahead in [true, false] {
            #expect(refusal(ahead: ahead) == nil)
            #expect(refusal(suspended: true, ahead: ahead) == .pumpBusy)
            #expect(refusal(uncertain: true, ahead: ahead) == .unconfirmed)
            #expect(refusal(bolusing: true, suspended: true, uncertain: true, ahead: ahead) == .unconfirmed)
            #expect(BolusOffer.refusal(nil, ahead: ahead) == .pumpBusy)
        }
        #expect(refusal(bolusing: true, ahead: true) == nil)
        #expect(refusal(bolusing: true, ahead: false) == .pumpBusy)
    }
}

/// Everything around the send step, which itself is the app's own code.
private final class FakePump: @unchecked Sendable {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var steps: [String] = []
    var amounts: [Double] = []
    var allowed = true
    var state: BolusOffer.PumpState? = .init(isBolusing: false, isSuspended: false, isUncertain: false)
    var boluses: [BolusOffer.PastBolus] = []
    var historyReadable = true
    /// Runs while the past boluses are being read, which is the last thing awaited before the pump.
    var duringHistory: () -> Void = {}
    var answer: (success: Bool, message: String)? = (true, "")

    var sender: BolusSender {
        BolusSender(
            isAllowed: { self.allowed },
            pump: { self.state },
            roundForPump: { units in (1 ... 600).map { Double($0) / 20 }.last { $0 <= units } ?? 0 },
            history: {
                self.steps.append("history")
                self.duringHistory()
                return self.historyReadable ? BolusOffer.History(determinedAt: self.start, boluses: self.boluses) : nil
            },
            enact: { amount, callback in
                self.steps.append("enact")
                self.amounts.append(amount)
                if let answer = self.answer { callback(answer.success, answer.message) }
            },
            currentDate: { self.start.addingTimeInterval(60) }
        )
    }

    func send(_ units: Decimal = 3.1, mayStart: Bool = true) async -> [BolusResult] {
        var results: [BolusResult] = []
        await sender.send(units, mayStart: {
            self.steps.append("mayStart")
            return mayStart
        }, report: { results.append($0) })
        return results
    }
}

@Suite("Bolus offer: sending") struct BolusSenderTests {
    private let pump = FakePump()

    private func notGiven(_ reason: BolusOffer.Reason) -> [BolusResult] { [.notGiven(reason: reason.text)] }

    @Test("Past boluses are read again, then the time is checked, then the pump is asked once") func order() async {
        #expect(await pump.send() == [.started])
        #expect(pump.steps == ["history", "mayStart", "enact"])
        #expect(pump.amounts == [3.1])
    }

    @Test("Too late means the pump is not asked") func tooLate() async {
        #expect(await pump.send(mayStart: false) == [.tooLate])
        #expect(pump.steps == ["history", "mayStart"])
    }

    @Test("Whatever changes while past boluses are read is noticed") func changes() async {
        pump.duringHistory = { self.pump.allowed = false }
        #expect(await pump.send() == notGiven(.off))
        pump.allowed = true
        pump.duringHistory = { self.pump.state?.isUncertain = true }
        #expect(await pump.send() == notGiven(.unconfirmed))
        pump.duringHistory = { self.pump.state = .init(isBolusing: true, isSuspended: false, isUncertain: false) }
        #expect(await pump.send() == notGiven(.pumpBusy))
        pump.duringHistory = { self.pump.state = nil }
        #expect(await pump.send() == notGiven(.pumpBusy))
        #expect(pump.amounts.isEmpty)
    }

    @Test("A bolus since the check, or an unreadable history, stops it") func history() async {
        let given = pump.start.addingTimeInterval(59)
        pump.boluses = [.init(date: given, units: 0.6, isSMB: true)]
        #expect(await pump.send() == [.started], "Under 20% of 3.1 U")
        pump.boluses = [.init(date: given, units: 0.65, isSMB: true)]
        #expect(await pump.send() == notGiven(.recentBolus))
        pump.boluses = [.init(date: given, units: 0.05, isSMB: false)]
        #expect(await pump.send() == notGiven(.recentBolus))
        pump.historyReadable = false
        #expect(await pump.send() == notGiven(.noData))
        #expect(pump.amounts == [3.1])
    }

    @Test("A dose the pump would round is not sent") func rounding() async {
        #expect(await pump.send(3.12) == notGiven(.pumpBusy))
        #expect(pump.amounts.isEmpty)
    }

    @Test("The pump's answer is passed on, and silence stays silence") func answers() async {
        pump.answer = (false, "Error! Bolus failed with error: comms lost")
        #expect(await pump.send() == [.unknown])
        pump.answer = (false, BolusResult.refusalText)
        #expect(await pump.send() == notGiven(.pumpBusy))
        pump.answer = nil
        #expect(await pump.send() == [])
    }
}

@Suite("Bolus offer: what the pump call means") struct BolusResultTests {
    @Test("Only Beta's own refusal, before the pump is asked, is certainly not given") func enactResults() {
        // The exact text APSManager.enactBolus gives when it refuses.
        let refusal = String(localized: "Error! Failed to enact bolus.", comment: "Error message for enacting a bolus")
        #expect(BolusResult(enacted: true, message: "Bolus enacted successfully.") == .started)
        #expect(BolusResult(enacted: false, message: refusal) == .notGiven(reason: BolusOffer.Reason.pumpBusy.text))
        #expect(BolusResult(enacted: false, message: "Error! Bolus failed with error: comms lost") == .unknown)
        #expect(BolusResult(enacted: false, message: "") == .unknown)
    }
}

@Suite("Carb widget: doses in the snapshot") struct CarbWidgetSnapshotDoseTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(_ glucose: Int, loop: TimeInterval = 0, doses: [Int: BolusOffer]? = nil) -> CarbWidget.Snapshot {
        CarbWidget.Snapshot(
            reading: CarbWidget.Reading(glucose: glucose, date: now, trend: nil, previous: nil),
            units: "mg/dL", high: 180, low: 70, target: 100, colorScheme: "staticColor", maxCarbs: 250,
            doses: doses, determinedAt: now.addingTimeInterval(loop),
            history: doses.map { _ in BolusOffer.History(determinedAt: now, boluses: []) }
        )
    }

    @Test("Doses are dropped with the glucose, loop or settings they came from") func dropped() {
        let old = snapshot(100, doses: [30: .dose(3.1)])
        #expect(snapshot(100).keepingDoses(from: old) == old)
        #expect(snapshot(110).keepingDoses(from: old).doses == nil)
        #expect(snapshot(100, loop: 300).keepingDoses(from: old).doses == nil)
        var newLimit = snapshot(100)
        newLimit.maxCarbs = 40
        #expect(newLimit.keepingDoses(from: old).doses == nil)
        #expect(snapshot(100).keepingDoses(from: nil).doses == nil)
    }

    @Test("The widget is redrawn for what it draws, not for doses waiting to be chosen") func redraw() {
        let old = snapshot(100, doses: [30: .dose(3.1)])
        #expect(!snapshot(100, loop: 300, doses: [30: .dose(2.9)]).looksDifferent(from: old))
        #expect(snapshot(110).looksDifferent(from: old))
        #expect(snapshot(100).looksDifferent(from: nil))
    }

    @Test("A choice shows its dose, or why there is none") func shownOffer() {
        func shown(_ offer: BolusOffer?, age: TimeInterval) -> BolusOffer {
            CarbWidget.Selection(id: "a", grams: 30, selectedAt: now, offer: offer)
                .shownOffer(reading: snapshot(100).reading, at: now.addingTimeInterval(age))
        }
        #expect(shown(.dose(3.1), age: 0) == .dose(3.1))
        #expect(shown(.dose(3.1), age: 601) == BolusOffer.none(.oldGlucose))
        #expect(shown(BolusOffer.none(.maxIOB), age: 0) == BolusOffer.none(.maxIOB))
        #expect(shown(nil, age: 0) == BolusOffer.none(.notReady))
        let unread = CarbWidget.Selection(id: "a", grams: 30, selectedAt: now, offer: .dose(3.1))
        #expect(unread.shownOffer(reading: nil, at: now) == BolusOffer.none(.oldGlucose))
    }

    @Test("Units show every decimal, in the user's format") func unitsText() throws {
        for text in trickyDoses + ["0.025", "1.375"] {
            let units = try #require(Decimal(string: text))
            #expect(CarbWidget.unitsText(units, locale: Locale(identifier: "en_US")) == text)
            let comma = text.replacingOccurrences(of: ".", with: ",")
            #expect(CarbWidget.unitsText(units, locale: Locale(identifier: "de_DE")) == comma)
        }
    }

    @Test("A save that never reported back names the units too") func overdueText() {
        var saving = CarbWidget.Saving(id: "a", grams: 30, startedAt: now)
        #expect(saving.overdueText.contains("30 g") && !saving.overdueText.contains("U"))
        saving.units = 3
        #expect(saving.overdueText.contains("30 g") && saving.overdueText.contains("3 U"))
    }
}

@Suite("Carb widget: choosing a bolus") struct CarbWidgetBolusStateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let store = CarbWidget.Store(defaults: UserDefaults(suiteName: "BolusOfferTests.\(UUID().uuidString)")!)

    private func chosen(_ grams: Int = 30, _ offer: BolusOffer? = .dose(3.1)) throws -> (CarbWidget.State, String) {
        var state = CarbWidget.State()
        state.select(grams, offer: offer, maxCarbs: 250, now: now)
        return (state, try #require(state.selection?.id))
    }

    private func claim(_ selection: CarbWidget.Selection, after seconds: TimeInterval) -> CarbWidget.Claim {
        store.update { $0.claim(id: selection.id, withBolus: true, now: now.addingTimeInterval(seconds)) }
    }

    @Test("An offer lasts 30 seconds") func offerLastsThirtySeconds() throws {
        let (state, id) = try chosen()
        var inTime = state
        guard case let .claimed(selection) = inTime.claim(id: id, withBolus: true, now: now.addingTimeInterval(29.9)) else {
            Issue.record("Should be claimed just before it expires")
            return
        }
        #expect(selection.offer == .dose(3.1))
        var late = state
        #expect(late.claim(id: id, withBolus: true, now: now.addingTimeInterval(30)) == .expired)
        #expect(late.saving == nil && !late.unsettledBolus)
    }

    @Test("A bolus cannot be confirmed when no dose was shown") func bolusNeedsADose() throws {
        for offer in [nil, BolusOffer.none(.recentBolus)] {
            var (state, id) = try chosen(30, offer)
            #expect(state.claim(id: id, withBolus: true, now: now) == .superseded)
            #expect(state.saving == nil && !state.unsettledBolus)
        }
    }

    @Test("A claimed bolus is unsettled until its result is known") func claimWithBolusIsUnsettled() throws {
        var (state, id) = try chosen()
        var carbsOnly = state
        _ = state.claim(id: id, withBolus: true, now: now)
        #expect(state.saving?.units == 3.1 && state.unsettledBolus)
        _ = carbsOnly.claim(id: id, withBolus: false, now: now)
        #expect(carbsOnly.saving != nil && carbsOnly.saving?.units == nil && !carbsOnly.unsettledBolus)
    }

    @Test("No dose is offered or given while an earlier bolus is unsettled") func unsettledBlocksOffers() throws {
        var state = CarbWidget.State()
        state.unsettledBolus = true
        state.select(30, offer: .dose(3.1), maxCarbs: 250, now: now)
        #expect(state.selection?.grams == 30)
        #expect(state.selection?.offer == BolusOffer.none(.noData))

        // Chosen just before the bolus became unsettled: the dose is hidden and cannot be claimed.
        var (slippedIn, id) = try chosen()
        slippedIn.unsettledBolus = true
        #expect(slippedIn.liveSelection(at: now)?.offer == BolusOffer.none(.noData))
        #expect(slippedIn.claim(id: id, withBolus: true, now: now) == .superseded)
        #expect(slippedIn.saving == nil && slippedIn.unsettledBolus)
    }

    @Test("Logging only carbs does not settle an earlier bolus") func carbsDoNotSettle() throws {
        var (state, id) = try chosen()
        state.unsettledBolus = true
        _ = state.claim(id: id, withBolus: false, now: now)
        state.finish(id: id, .logged(grams: 30, at: now))
        #expect(state.outcome == .logged(grams: 30, at: now))
        #expect(state.unsettledBolus)
    }

    @Test("Opening Beta settles an unknown bolus, but not one that is running") func openingBetaSettles() throws {
        var (state, id) = try chosen()
        _ = state.claim(id: id, withBolus: true, now: now)
        let running = state
        state.appOpened(now: now.addingTimeInterval(29))
        #expect(state == running)
        state.appOpened(now: now.addingTimeInterval(30))
        #expect(state.saving == nil && !state.unsettledBolus)

        var unknown = running
        unknown.finish(id: id, .bolusUnknown(grams: 30, units: 3.1, at: now))
        #expect(unknown.unsettledBolus)
        unknown.appOpened(now: now.addingTimeInterval(5))
        #expect(!unknown.unsettledBolus)
    }

    @Test("Opening Beta settles nothing while the pump may still be working on the bolus") func openedWhileRunning() throws {
        store.choose { $0.select(30, offer: .dose(3.1), maxCarbs: nil, now: now) }
        let first = try #require(store.state.selection)
        _ = claim(first, after: 0)
        store.bolusStarted(id: first.id)
        let running = store.state
        store.appOpened(now: now.addingTimeInterval(45))
        #expect(store.state == running)

        // Past the 30 seconds carbs may be chosen again, but no dose.
        store.choose { $0.select(15, offer: .dose(1.5), maxCarbs: nil, now: now.addingTimeInterval(46)) }
        let second = try #require(store.state.selection)
        #expect(second.offer == BolusOffer.none(.noData))
        #expect(claim(second, after: 47) == .superseded)

        // Logging only carbs meanwhile must not lose track of the bolus.
        store.choose { $0.select(15, offer: nil, maxCarbs: nil, now: now.addingTimeInterval(48)) }
        let carbs = try #require(store.state.selection)
        store.update { _ = $0.claim(id: carbs.id, withBolus: false, now: now.addingTimeInterval(49)) }
        store.update { _ = $0.finish(id: carbs.id, .logged(grams: 15, at: now.addingTimeInterval(49))) }
        #expect(store.state.unsettledBolus)

        store.update { _ = $0.finish(id: first.id, .bolusNotGiven(grams: 30, reason: "x", at: now.addingTimeInterval(50))) }
        store.bolusReturned(id: first.id)
        #expect(!store.state.unsettledBolus, "A certain result settles it")
        #expect(store.state.outcome == .logged(grams: 15, at: now.addingTimeInterval(49)))
    }

    @Test("A bolus that returns unknown stays unsettled until Beta is next opened") func returnedUnknown() throws {
        store.choose { $0.select(30, offer: .dose(3.1), maxCarbs: nil, now: now) }
        let first = try #require(store.state.selection)
        _ = claim(first, after: 0)
        store.bolusStarted(id: first.id)
        store.appOpened(now: now.addingTimeInterval(45))
        store.update { _ = $0.finish(id: first.id, .bolusUnknown(grams: 30, units: 3.1, at: now.addingTimeInterval(50))) }
        store.bolusReturned(id: first.id)
        #expect(store.state.unsettledBolus)
        store.appOpened(now: now.addingTimeInterval(60))
        #expect(!store.state.unsettledBolus)
    }

    @Test("If Beta was killed during a bolus, opening it settles") func killed() throws {
        store.choose { $0.select(30, offer: .dose(3.1), maxCarbs: nil, now: now) }
        _ = claim(try #require(store.state.selection), after: 0)
        // A new process knows of no running bolus.
        store.appOpened(now: now.addingTimeInterval(45))
        #expect(!store.state.unsettledBolus && store.state.saving == nil)
    }

    @Test("A result that arrives after Beta was opened is still shown") func resultAfterOpening() throws {
        var (state, id) = try chosen()
        _ = state.claim(id: id, withBolus: true, now: now)
        let later = now.addingTimeInterval(300)
        state.appOpened(now: later)
        let notGiven = CarbWidget.Outcome.bolusNotGiven(grams: 30, reason: "late", at: later)
        let first = state.finish(id: id, notGiven)
        #expect(first)
        #expect(state.outcome == notGiven)
        let second = state.finish(id: id, .bolused(grams: 30, units: 3.1, at: later))
        #expect(!second, "Only the first result counts")
        #expect(state.outcome == notGiven)
    }

    @Test("A stray old button does not hide what happened to a bolus") func strayTapKeepsResult() throws {
        let results: [CarbWidget.Outcome] = [
            .bolused(grams: 30, units: 3.1, at: now),
            .bolusNotGiven(grams: 30, reason: "late", at: now),
            .bolusUnknown(grams: 30, units: 3.1, at: now)
        ]
        for result in results {
            var state = CarbWidget.State()
            state.outcome = result
            state.reject(.failed(message: "expired", at: now))
            #expect(state.outcome == result)
        }
    }

    @Test("A changed dose comes back as a new choice") func reofferIsReadBack() throws {
        store.choose { $0.select(30, offer: .dose(3.1), maxCarbs: nil, now: now) }
        let old = try #require(store.state.selection)
        _ = claim(old, after: 0)
        store.update { $0.offerAgain(old, offer: .dose(2.9), now: now.addingTimeInterval(2)) }

        let new = try #require(store.state.selection)
        #expect(new.id != old.id && new.grams == 30)
        #expect(new.offer == .dose(2.9) && new.doseChanged == true)
        #expect(new.selectedAt == now.addingTimeInterval(2))
        #expect(store.state.saving == nil && !store.state.unsettledBolus)
        #expect(claim(old, after: 3) == .alreadyClaimed)

        // Once the new choice is used too, the first one, still in the extension's storage, must stay closed.
        #expect(claim(new, after: 4) == .claimed(new))
        store.update { $0.finish(id: new.id, .bolused(grams: 30, units: 2.9, at: now.addingTimeInterval(5))) }
        #expect(store.state.selection == nil)
        #expect(claim(old, after: 6) == .expired)
        #expect(store.state.saving == nil)
    }

    @Test("A newer choice replaces a changed dose") func newerChoiceWins() throws {
        store.choose { $0.select(30, offer: .dose(3.1), maxCarbs: nil, now: now) }
        let old = try #require(store.state.selection)
        _ = claim(old, after: 0)
        store.update { $0.offerAgain(old, offer: .dose(2.9), now: now.addingTimeInterval(2)) }
        let reoffer = try #require(store.state.selection)
        store.choose { $0.select(15, offer: .dose(1.5), maxCarbs: nil, now: now.addingTimeInterval(3)) }
        #expect(store.state.selection?.grams == 15)
        #expect(claim(reoffer, after: 4) == .superseded)
        #expect(store.state.selection == nil)
    }

    @Test("Values stored by an older build still decode") func oldStoredValuesDecode() throws {
        let state = try JSONDecoder().decode(CarbWidget.State.self, from: Data("""
        {"saving":{"id":"a","grams":30,"startedAt":0},"lastClaimedID":"a","closedSelectionID":"a",
        "selection":{"id":"b","grams":15,"selectedAt":0},"outcome":{"logged":{"grams":30,"at":0}}}
        """.utf8))
        #expect(state.saving?.grams == 30 && state.saving?.units == nil)
        #expect(state.selection?.grams == 15 && state.selection?.offer == nil)
        #expect(state.lastClaimedID == "a" && state.closedSelectionID == "a")
        #expect(state.outcome == .logged(grams: 30, at: Date(timeIntervalSinceReferenceDate: 0)))
        #expect(!state.unsettledBolus && state.reoffer == nil)
        #expect(try JSONDecoder().decode(CarbWidget.State.self, from: Data("{}".utf8)) == CarbWidget.State())

        let snapshot = try JSONDecoder().decode(CarbWidget.Snapshot.self, from: Data("""
        {"units":"mg/dL","high":180,"low":70,"target":100,"colorScheme":"staticColor","maxCarbs":250}
        """.utf8))
        #expect(snapshot.maxCarbs == 250 && snapshot.doses == nil)
    }

    // State decodes by hand, so a field left out there would be lost without this.
    @Test("Every stored field survives storage") func stateRoundTrip() throws {
        let choice = CarbWidget.Selection(id: "a", grams: 30, selectedAt: now, offer: .dose(3.1), doseChanged: true)
        let outcomes: [CarbWidget.Outcome] = [
            .bolused(grams: 30, units: 3.1, at: now),
            .bolusNotGiven(grams: 30, reason: "late", at: now),
            .bolusUnknown(grams: 30, units: 3.1, at: now)
        ]
        for outcome in outcomes {
            var state = CarbWidget.State()
            state.selection = choice
            state.saving = CarbWidget.Saving(id: "b", grams: 45, startedAt: now, units: 4.55)
            state.outcome = outcome
            state.lastClaimedID = "c"
            state.finishedID = "d"
            state.closedSelectionID = "e"
            state.bolusClaimID = "f"
            state.unsettledBolus = true
            state.reoffer = choice
            let decoded = try JSONDecoder().decode(CarbWidget.State.self, from: JSONEncoder().encode(state))
            #expect(decoded == state)
        }
        var snapshot = CarbWidget.Snapshot(
            reading: nil, units: "mg/dL", high: 180, low: 70, target: 100, colorScheme: "staticColor", maxCarbs: 250
        )
        snapshot.doses = [15: .dose(1.55), 30: BolusOffer.none(.maxIOB)]
        #expect(try JSONDecoder().decode(CarbWidget.Snapshot.self, from: JSONEncoder().encode(snapshot)) == snapshot)
    }
}

@Suite("Carb widget: logging with a bolus") struct CarbWidgetBolusLoggerTests {
    /// Records calls in order, and holds a clock the fakes can move.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storedCalls: [String] = []
        private var storedUnits: [Decimal] = []
        private var elapsed: TimeInterval = 0
        let start = Date()

        var calls: [String] { lock.withLock { storedCalls } }
        var units: [Decimal] { lock.withLock { storedUnits } }
        var now: Date { lock.withLock { start.addingTimeInterval(elapsed) } }
        func call(_ name: String) { lock.withLock { storedCalls.append(name) } }
        func deliver(_ units: Decimal) { lock.withLock { storedUnits.append(units) } }
        func advance(_ seconds: TimeInterval) { lock.withLock { elapsed += seconds } }
    }

    private struct TestError: Error {}

    private let store = CarbWidget.Store(defaults: UserDefaults(suiteName: "BolusOfferTests.\(UUID().uuidString)")!)
    private let recorder = Recorder()

    private func logger(
        fresh: BolusOffer = .dose(3.1),
        maxCarbs: Decimal = 250,
        ready: @escaping () async throws -> Void = {},
        duringDose: @escaping () -> Void = {},
        duringSave: @escaping () throws -> Void = {},
        beforePump: @escaping () -> Void = {},
        bolus: @escaping (@escaping (BolusResult) -> Void) async -> Void = { $0(.started) }
    ) -> CarbWidgetLogger {
        CarbWidgetLogger(
            store: store,
            waitUntilReady: ready,
            maxCarbs: { maxCarbs },
            dose: { [recorder] _ in
                recorder.call("dose")
                duringDose()
                return fresh
            },
            save: { [recorder] _, _ in
                recorder.call("saveCarbs")
                try duringSave()
            },
            bolus: { [recorder] units, mayStart, report in
                beforePump()
                guard mayStart() else { return report(.tooLate) }
                recorder.call("bolus")
                recorder.deliver(units)
                await bolus(report)
            },
            currentDate: { [recorder] in recorder.now }
        )
    }

    private func choose(_ grams: Int = 30, _ offer: BolusOffer? = .dose(3.1)) throws -> String {
        store.choose { $0.select(grams, offer: offer, maxCarbs: nil, now: recorder.now) }
        return try #require(store.state.selection?.id)
    }

    private var failure: String? {
        if case let .failed(message, _) = store.state.outcome { return message }
        return nil
    }

    private var notGivenReason: String? {
        if case let .bolusNotGiven(30, reason, _) = store.state.outcome { return reason }
        return nil
    }

    private var isUnknown: Bool {
        if case .bolusUnknown(30, 3.1, _) = store.state.outcome { return true }
        return false
    }

    @Test("Dose is checked, then carbs are saved, then the bolus is given") func runsInOrder() async throws {
        let id = try choose()
        await logger().log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose", "saveCarbs", "bolus"])
        #expect(recorder.units == [3.1])
        #expect(store.state.outcome == .bolused(grams: 30, units: 3.1, at: recorder.now))
        #expect(store.state.saving == nil && !store.state.unsettledBolus)
    }

    @Test("Carbs only never works out or gives a bolus") func carbsOnlyNeverBoluses() async throws {
        let id = try choose()
        await logger().log(selectionID: id, withBolus: false, tappedAt: recorder.now)
        #expect(recorder.calls == ["saveCarbs"])
        #expect(store.state.outcome == .logged(grams: 30, at: recorder.now))
    }

    @Test("A refused dose saves nothing, gives nothing and says why", arguments: allReasons)
    func refusalTouchesNothing(reason: BolusOffer.Reason) async throws {
        let id = try choose()
        await logger(fresh: BolusOffer.none(reason)).log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose"])
        #expect(failure?.contains(reason.text) == true)
        #expect(store.state.saving == nil && !store.state.unsettledBolus)
    }

    @Test("Over max carbs saves nothing and gives nothing") func overMaxCarbs() async throws {
        let id = try choose()
        await logger(maxCarbs: 20).log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls.isEmpty)
        #expect(failure != nil && !store.state.unsettledBolus)
    }

    @Test("A changed dose is shown again instead of given", arguments: [Decimal(2.9), Decimal(3.15)])
    func changedDoseAsksAgain(fresh: Decimal) async throws {
        let id = try choose()
        let logger = logger(fresh: .dose(fresh))
        await logger.log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose"])
        let offered = try #require(store.state.liveSelection(at: recorder.now))
        #expect(offered.offer == .dose(fresh) && offered.doseChanged == true && offered.id != id)
        #expect(store.state.outcome == nil && !store.state.unsettledBolus)

        await logger.log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        await logger.log(selectionID: id, withBolus: false, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose"])
        #expect(store.state.selection == offered)

        await logger.log(selectionID: offered.id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose", "dose", "saveCarbs", "bolus"])
        #expect(recorder.units == [fresh])
    }

    @Test("A changed dose worked out too late is not offered") func changedDoseTooLate() async throws {
        let id = try choose()
        await logger(fresh: .dose(2.9), duringDose: { [recorder] in recorder.advance(25) })
            .log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose"])
        #expect(store.state.selection == nil && failure != nil)
    }

    @Test("Many taps on either button give one entry and one bolus") func doubleTapGivesOnce() async throws {
        let id = try choose()
        let tappedAt = recorder.now
        let logger = logger(bolus: { report in
            try? await Task.sleep(for: .milliseconds(20))
            report(.started)
        })
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 20 { group.addTask { await logger.log(selectionID: id, withBolus: true, tappedAt: tappedAt) } }
        }
        await logger.log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        await logger.log(selectionID: id, withBolus: false, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose", "saveCarbs", "bolus"])
        #expect(store.state.outcome == .bolused(grams: 30, units: 3.1, at: recorder.now))
    }

    @Test("If the carbs fail to save, no bolus is given") func carbsFailStopsBolus() async throws {
        let id = try choose()
        await logger(duringSave: { throw TestError() }).log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose", "saveCarbs"])
        #expect(failure != nil && !store.state.unsettledBolus)
    }

    @Test("Beta resuming too late after the save gives no bolus and says so") func lateAfterSave() async throws {
        let id = try choose()
        await logger(duringSave: { [recorder] in recorder.advance(25) })
            .log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose", "saveCarbs"])
        #expect(notGivenReason != nil)
        #expect(!store.state.unsettledBolus)
    }

    @Test("Time lost after the last check here is caught just before the pump is asked", arguments: [24.9, 25, 300])
    func lateAtThePump(delay: TimeInterval) async throws {
        let id = try choose()
        await logger(beforePump: { [recorder] in recorder.advance(delay) })
            .log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        let inTime = delay < 25
        #expect(recorder.calls == ["dose", "saveCarbs"] + (inTime ? ["bolus"] : []))
        #expect((notGivenReason == "Beta took too long") == !inTime)
        #expect(!store.state.unsettledBolus)
    }

    @Test("The same is said when opening Beta is what resumed it") func lateAfterSaveAndOpened() async throws {
        let id = try choose()
        await logger(duringSave: { [recorder, store] in
            recorder.advance(300)
            store.update { $0.appOpened(now: recorder.now) }
        }).log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls == ["dose", "saveCarbs"])
        #expect(notGivenReason != nil)
    }

    @Test("A start too slow before the save touches nothing") func lateBeforeSave() async throws {
        let id = try choose()
        await logger(ready: { [recorder] in recorder.advance(25) })
            .log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(!recorder.calls.contains("saveCarbs") && !recorder.calls.contains("bolus"))
        #expect(failure != nil && !store.state.unsettledBolus)
    }

    @Test("Not given is settled; unknown is not") func notGivenAndUnknown() async throws {
        await logger(bolus: { $0(.notGiven(reason: "pump said no")) })
            .log(selectionID: try choose(), withBolus: true, tappedAt: recorder.now)
        #expect(notGivenReason == "pump said no")
        #expect(!store.state.unsettledBolus)

        recorder.advance(1)
        await logger(bolus: { $0(.unknown) }).log(selectionID: try choose(), withBolus: true, tappedAt: recorder.now)
        #expect(isUnknown && store.state.unsettledBolus)

        store.update { $0.appOpened(now: recorder.now) }
        recorder.advance(1)
        await logger(bolus: { _ in }).log(selectionID: try choose(), withBolus: true, tappedAt: recorder.now)
        #expect(isUnknown && store.state.unsettledBolus, "No report at all is unknown")
        #expect(recorder.units.count == 3, "Never sent again by itself")
    }

    @Test("The result shows as soon as it is reported, and only the first counts") func reportsBeforeBolusReturns() async throws {
        let id = try choose()
        await logger(bolus: { [recorder, store] report in
            report(.started)
            #expect(store.state.outcome == .bolused(grams: 30, units: 3.1, at: recorder.now))
            #expect(!store.state.unsettledBolus)
            report(.unknown)
            // A new choice hides the result; returning late must not then turn it into "not confirmed".
            recorder.advance(5)
            store.choose { $0.select(15, offer: nil, maxCarbs: nil, now: recorder.now) }
        }).log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(store.state.selection?.grams == 15)
        #expect(!isUnknown && !store.state.unsettledBolus)
    }

    @Test("If Beta cannot start, nothing was given") func failedStartIsCertain() async throws {
        let id = try choose()
        await logger(ready: { throw TestError() }).log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(recorder.calls.isEmpty)
        #expect(failure != nil && !store.state.unsettledBolus)
    }

    @Test("Beta opened while the pump is slow to answer settles nothing until it does") func openedDuringBolus() async throws {
        let id = try choose()
        await logger(bolus: { [recorder, store] report in
            recorder.advance(40)
            store.appOpened(now: recorder.now)
            #expect(store.state.unsettledBolus && store.state.saving?.id == id)
            report(.unknown)
        }).log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(isUnknown && store.state.unsettledBolus)
        store.appOpened(now: recorder.now)
        #expect(!store.state.unsettledBolus, "The logger must say when the bolus has returned")
    }

    @Test("A small bolus from the loop between the check and the send means NOT given") func smallBolusBetween() async throws {
        let pump = FakePump()
        let id = try choose()
        let logger = CarbWidgetLogger(
            store: store,
            waitUntilReady: {},
            maxCarbs: { 250 },
            dose: { _ in .dose(3.1) },
            save: { _, _ in
                pump.boluses.append(.init(date: pump.start.addingTimeInterval(59), units: 0.7, isSMB: true))
            },
            bolus: { units, mayStart, report in await pump.sender.send(units, mayStart: mayStart, report: report) },
            currentDate: { [recorder] in recorder.now }
        )
        await logger.log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(notGivenReason == BolusOffer.Reason.recentBolus.text)
        #expect(pump.amounts.isEmpty && !store.state.unsettledBolus)
    }

    @Test("A send delayed past the limit is stopped by the real send step") func lateInSender() async throws {
        let pump = FakePump()
        pump.duringHistory = { [recorder] in recorder.advance(25) }
        let id = try choose()
        let logger = CarbWidgetLogger(
            store: store,
            waitUntilReady: {},
            maxCarbs: { 250 },
            dose: { _ in .dose(3.1) },
            save: { _, _ in },
            bolus: { units, mayStart, report in await pump.sender.send(units, mayStart: mayStart, report: report) },
            currentDate: { [recorder] in recorder.now }
        )
        await logger.log(selectionID: id, withBolus: true, tappedAt: recorder.now)
        #expect(BolusResult.notGiven(reason: notGivenReason ?? "") == .tooLate)
        #expect(pump.amounts.isEmpty)
    }
}
