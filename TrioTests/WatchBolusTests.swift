import Foundation
import Testing
#if canImport(CoreData)
    import CoreData
    import LoopKit
    import Swinject
#endif

@testable import Trio

@Suite("Watch bolus: messages") struct WatchBolusMessageTests {
    /// Builds the message the way the Garmin link delivers it.
    private func request(_ message: [String: Any]) -> WatchBolus.Request? {
        WatchBolus.Request(NSDictionary(dictionary: message))
    }

    private func give(id: Any = "a1", grams: Any = 45, centiunits: Any = 420) -> WatchBolus.Request? {
        request(["t": "give", "id": id, "g": grams, "cu": centiunits, "w": 0])
    }

    @Test("Each message in the table is understood") func parsesEveryRequest() {
        #expect(request(["t": "status"]) == .status(n: nil))
        #expect(request(["t": "offer", "g": 45]) == .offer(grams: 45))
        #expect(give() == .give(id: "a1", grams: 45, centiunits: 420, waited: 0))
        #expect(request(["t": "outcome", "id": "a1"]) == .outcome(id: "a1"))
        #expect(request(["t": "stop", "id": "a1"]) == .stop(id: "a1"))
        #expect(request(["t": "status", "extra": 1]) == .status(n: nil))
    }

    @Test("A status ask may carry a number, and a bad one doesn't lose the ask") func parsesStatusNumber() {
        #expect(request(["t": "status", "n": NSNumber(value: 7)]) == .status(n: 7))
        #expect(request(["t": "status", "n": 0]) == .status(n: 0))
        // The watch uses its clock time in seconds, in a 32-bit number.
        #expect(request(["t": "status", "n": 1_800_000_000]) == .status(n: 1_800_000_000))
        #expect(request(["t": "status", "n": NSNumber(value: Int32.max)]) == .status(n: 2_147_483_647))
        for value: Any in [-1, 1.5, "7", true, NSNull(), Double.nan, Int.max] {
            #expect(request(["t": "status", "n": value]) == .status(n: nil), "n: \(value)")
        }
    }

    @Test("Grams and dose must be whole numbers, zero or more") func parsesNumbersFromTheWatch() {
        let expected = WatchBolus.Request.give(id: "a1", grams: 45, centiunits: 420, waited: 0)
        #expect(give(grams: NSNumber(value: 45), centiunits: NSNumber(value: 420)) == expected)
        #expect(give(grams: NSNumber(value: 45.0), centiunits: NSNumber(value: 420.0)) == expected)
        #expect(give(grams: NSNumber(value: 0), centiunits: NSNumber(value: 1)) == .give(id: "a1", grams: 0, centiunits: 1, waited: 0))

        let bad: [Any] = [
            -1, 4.5, "45", true, false, NSNumber(value: true), NSNumber(value: false), NSNull(),
            Double.nan, Double.infinity, -Double.infinity, 1e30, Int.max, Int.min
        ]
        for value in bad {
            #expect(give(grams: value) == nil, "grams: \(value)")
            #expect(give(centiunits: value) == nil, "centiunits: \(value)")
            #expect(request(["t": "offer", "g": value]) == nil, "offer: \(value)")
        }

        #expect(request(["t": "offer"]) == nil)
        #expect(request(["t": "give", "id": "a1", "g": 45, "w": 0]) == nil)
        #expect(request(["t": "give", "id": "a1", "cu": 420, "w": 0]) == nil)
    }

    @Test("A give without a usable wait is still understood, so that it gets an answer") func parsesTheWait() {
        func waited(_ value: Any) -> WatchBolus.Request? {
            request(["t": "give", "id": "a1", "g": 45, "cu": 420, "w": value])
        }
        func expected(_ waited: Int?) -> WatchBolus.Request { .give(id: "a1", grams: 45, centiunits: 420, waited: waited) }
        #expect(waited(NSNumber(value: 7)) == expected(7))
        #expect(waited(0) == expected(0))
        for value: Any in [-1, 1.5, "7", true, NSNull(), Double.nan, Int.max] {
            #expect(waited(value) == expected(nil), "w: \(value)")
        }
        #expect(request(["t": "give", "id": "a1", "g": 45, "cu": 420]) == expected(nil))
    }

    @Test("An id must be text that isn't empty") func rejectsBadIDs() {
        for id: Any in ["", 7, NSNull()] {
            #expect(give(id: id) == nil)
            #expect(request(["t": "outcome", "id": id]) == nil)
            #expect(request(["t": "stop", "id": id]) == nil)
        }
        #expect(request(["t": "give", "g": 45, "cu": 420]) == nil)
        #expect(request(["t": "outcome"]) == nil)
        #expect(request(["t": "stop"]) == nil)
    }

    @Test("Anything else is ignored") func rejectsUnknownMessages() {
        #expect(WatchBolus.Request("status") == nil)
        #expect(WatchBolus.Request(5) == nil)
        #expect(request([:]) == nil)
        #expect(request(["t": 1]) == nil)
        #expect(request(["t": "bolus", "id": "a1", "g": 45, "cu": 420]) == nil)
    }

    private func same(_ reply: [String: Any]?, _ expected: [String: Any]) -> Bool {
        guard let reply else { return false }
        return NSDictionary(dictionary: reply) == NSDictionary(dictionary: expected)
    }

    @Test("Replies hold what the message table lists") func buildsReplies() {
        var entry = WatchBolus.Entry(
            id: "a1", grams: 45, offeredAt: Date(), centiunits: 420, doneCentiunits: 0, phase: .offered, reason: nil
        )
        #expect(same(WatchBolus.offerReply(entry), ["t": "offer", "id": "a1", "g": 45, "cu": 420, "ttl": 60]))
        #expect(WatchBolus.resultReply(entry) == nil, "An unused offer has no result to report")

        entry.phase = .endedEarly
        entry.doneCentiunits = 180
        #expect(same(
            WatchBolus.resultReply(entry),
            ["t": "result", "id": "a1", "s": "endedEarly", "g": 45, "cu": 420, "done": 180]
        ))
        entry.phase = .refused
        entry.reason = .maxIOB
        #expect(WatchBolus.resultReply(entry)?["why"] as? String == "maxIOB")

        #expect(same(WatchBolus.notFoundReply(id: "a1"), ["t": "result", "id": "a1", "s": "notFound"]))
        #expect(same(WatchBolus.noReply(.oldGlucose), ["t": "no", "why": "oldGlucose"]))
    }

    @Test("Status leaves out what Beta doesn't know") func buildsStatus() {
        let full = WatchBolus.statusReply(
            n: 7, glucose: 140, trend: "Flat", age: 90, mmol: true, iob: -25, step: 5, maxCentiunits: 1000, maxGrams: 250, why: nil
        )
        #expect(same(full, [
            "t": "status", "n": 7, "bg": 140, "trend": "Flat", "age": 90, "mmol": 1, "iob": -25,
            "step": 5, "maxcu": 1000, "maxg": 250, "ok": 1
        ]))
        let empty = WatchBolus.statusReply(
            n: nil, glucose: nil, trend: nil, age: nil, mmol: false, iob: nil, step: 10, maxCentiunits: 0, maxGrams: 0, why: .noData
        )
        #expect(same(empty, ["t": "status", "mmol": 0, "step": 10, "maxcu": 0, "maxg": 0, "ok": 0, "why": "noData"]))
    }
}

@Suite("Watch bolus: ledger") final class WatchBolusLedgerTests {
    private let folder: URL
    private let file: URL
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        file = folder.appendingPathComponent("ledger.json")
        try makeFolder()
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Without its folder the file can't be written, whoever runs the tests.
    private func makeUnwritable() throws {
        try FileManager.default.removeItem(at: folder)
    }

    /// Each call acts like a fresh start of the app on the same file.
    private func openLedger() -> WatchBolusLedger {
        WatchBolusLedger(file: file, now: { [unowned self] in self.now })
    }

    private func isClaimed(_ claim: WatchBolus.Claim) -> Bool {
        if case .claimed = claim { return true }
        return false
    }

    @Test("An offer works once") func claimWorksOnce() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(offer.phase == .offered)
        #expect(ledger.entry(offer.id) == offer)

        var expected = offer
        expected.centiunits = 400
        expected.phase = .working
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 400, waited: 0) == .claimed(expected), "The confirmed dose is recorded")
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 400, waited: 0) == .used)
        #expect(ledger.entry(offer.id) == expected)
    }

    @Test("An offer lasts 60 seconds by Beta's clock") func claimExpires() throws {
        let ledger = openLedger()
        let start = now
        func claim(after seconds: TimeInterval) throws -> WatchBolus.Claim {
            now = start
            let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
            now = start.addingTimeInterval(seconds)
            // Sent without delay, so only the offer's age decides.
            return ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: max(0, Int(seconds)))
        }
        #expect(try isClaimed(claim(after: 0)))
        #expect(try isClaimed(claim(after: 59)))
        #expect(try claim(after: 60) == .expired)
        #expect(try claim(after: 3600) == .expired)
        #expect(try claim(after: -1) == .expired, "The clock was set back")
    }

    @Test("An expired offer stays dead if the clock is then set back") func expiredStaysExpired() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        now += 60
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 60) == .expired)
        now -= 30
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 30) == .used)
        #expect(openLedger().claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .used)
        #expect(ledger.entry(offer.id)?.phase == .refused)
        #expect(ledger.entry(offer.id)?.reason == .expired)
    }

    /// The offer is used `age` seconds after it was made, by a message sent `waited` seconds after it reached the watch.
    /// The rest is how long the messages were held up.
    @Test("A give held up for over 10 seconds, or with a wait that can't be true, closes the offer", arguments: [
        (age: 5, waited: 5, isAllowed: true), (30, 20, true), (30, 19, false), (59, 0, false),
        (10, 0, true), (11, 0, false),
        // Clocks and rounding differ a little, but the watch can't have had the offer for longer than it has existed.
        (5, 7, true), (5, 8, false),
        (5, nil, false), (5, -1, false)
    ] as [(age: Int, waited: Int?, isAllowed: Bool)]) func heldUpGiveIsRefused(
        age: Int, waited: Int?, isAllowed: Bool
    ) throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        now += TimeInterval(age)
        let claim = ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: waited)
        #expect(isClaimed(claim) == isAllowed)
        guard !isAllowed else { return }

        #expect(claim == .expired)
        expectClosed(offer, in: ledger)
        #expect(openLedger().entry(offer.id)?.reason == .expired)
    }

    @Test("Grams must match the offer") func gramsMustMatchTheOffer() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(ledger.claim(id: offer.id, grams: 60, centiunits: 420, waited: 0) == .notFound)
        #expect(ledger.entry(offer.id) == offer)
        #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0)))
    }

    @Test("An unknown id is not found, and other offers are untouched") func unknownIDIsNotFound() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(ledger.claim(id: "nope", grams: 45, centiunits: 420, waited: 0) == .notFound)
        #expect(ledger.entry("nope") == nil)
        #expect(ledger.entry(offer.id) == offer)
    }

    @Test("A used offer stays used at any age, with any grams, after a restart") func usedStaysUsed() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0)))
        ledger.finish(id: offer.id, phase: .delivered, done: 420, reason: nil)
        for seconds: TimeInterval in [0, 60, 3600, -7200] {
            now += seconds
            #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .used)
            #expect(ledger.claim(id: offer.id, grams: 60, centiunits: 420, waited: 0) == .used)
            #expect(openLedger().claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .used)
        }
    }

    @Test("Twenty claims at the same moment give one dose") func twentyClaimsAtOnce() throws {
        let ledger = openLedger()
        for _ in 0 ..< 20 {
            let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
            let lock = NSLock()
            nonisolated(unsafe) var claims: [WatchBolus.Claim] = []
            DispatchQueue.concurrentPerform(iterations: 20) { _ in
                let claim = ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0)
                lock.lock()
                claims.append(claim)
                lock.unlock()
            }
            #expect(claims.filter(isClaimed).count == 1)
            #expect(claims.filter { $0 == .used }.count == 19)
        }
    }

    @Test("Work cut off by a restart reads as unknown") func restartMakesWorkUnknown() throws {
        let ledger = openLedger()
        let working = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(isClaimed(ledger.claim(id: working.id, grams: 45, centiunits: 420, waited: 0)))
        let delivering = try #require(ledger.offer(grams: 30, centiunits: 300))
        #expect(isClaimed(ledger.claim(id: delivering.id, grams: 30, centiunits: 300, waited: 0)))
        let delivered = try #require(ledger.offer(grams: 20, centiunits: 200))
        #expect(isClaimed(ledger.claim(id: delivered.id, grams: 20, centiunits: 200, waited: 0)))
        ledger.finish(id: delivering.id, phase: .delivering, done: 100, reason: nil)
        ledger.finish(id: delivered.id, phase: .delivered, done: 200, reason: nil)

        let restarted = openLedger()
        #expect(restarted.entry(working.id)?.phase == .unknown)
        #expect(restarted.entry(delivering.id)?.phase == .unknown)
        #expect(restarted.entry(delivering.id)?.doneCentiunits == 100)
        #expect(restarted.entry(delivered.id)?.phase == .delivered)
        #expect(restarted.claim(id: working.id, grams: 45, centiunits: 420, waited: 0) == .used)
        #expect(restarted.claim(id: delivering.id, grams: 30, centiunits: 300, waited: 0) == .used)
    }

    @Test("If the file can't be written, nothing is offered or claimed") func unwritableFileRefuses() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        try makeUnwritable()
        #expect(ledger.offer(grams: 30, centiunits: 300) == nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .notSaved)
    }

    @Test("An offer whose claim wasn't saved can't be used later") func unsavedClaimIsDead() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        try makeUnwritable()
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .notSaved)
        #expect(ledger.entry(offer.id)?.phase == .refused)
        #expect(ledger.entry(offer.id)?.reason == .saveFailed)

        // Writing works again. The user was told "refused" and asks for a new offer; the old message then turns up late.
        try makeFolder()
        #expect(ledger.offer(grams: 45, centiunits: 420) != nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .used)
        #expect(openLedger().claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .used)
    }

    @Test("A damaged file starts empty") func corruptFileStartsEmpty() throws {
        let first = openLedger()
        let used = try #require(first.offer(grams: 45, centiunits: 420))
        #expect(isClaimed(first.claim(id: used.id, grams: 45, centiunits: 420, waited: 0)))
        let unused = try #require(first.offer(grams: 45, centiunits: 420))
        try Data("not json".utf8).write(to: file)

        let ledger = openLedger()
        for id in [used.id, unused.id] {
            #expect(ledger.entry(id) == nil)
            #expect(ledger.claim(id: id, grams: 45, centiunits: 420, waited: 0) == .notFound)
        }
        #expect(ledger.offer(grams: 45, centiunits: 420) != nil, "It works again from here")
    }

    /// Stands in for a phone that restarted and hasn't been unlocked: the file is there but can't be read.
    @Test("A file that can't be read yet is left alone, and read once it can be") func unreadableFileIsKept() throws {
        let first = openLedger()
        let offer = try #require(first.offer(grams: 45, centiunits: 420))
        #expect(isClaimed(first.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0)))

        let aside = folder.appendingPathComponent("aside.json")
        try FileManager.default.moveItem(at: file, to: aside)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        let ledger = openLedger()
        #expect(ledger.offer(grams: 30, centiunits: 300) == nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .unreadable)
        #expect(ledger.entry(offer.id) == nil)
        ledger.finish(id: offer.id, phase: .delivered, done: 420, reason: nil)

        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: aside, to: file)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .used)
        #expect(ledger.entry(offer.id)?.phase == .unknown)
        #expect(ledger.offer(grams: 30, centiunits: 300) != nil)
    }

    /// The same, using file permissions. They don't bind root, so this can't run as root.
    @Test("A file without read permission is not overwritten", .enabled(if: getuid() != 0)) func lockedFileIsNotOverwritten() throws {
        #expect(openLedger().offer(grams: 45, centiunits: 420) != nil)
        let before = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        #expect(openLedger().offer(grams: 30, centiunits: 300) == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == before)
    }

    @Test("Finishing moves forward only") func finishNeverRevives() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))

        ledger.finish(id: offer.id, phase: .delivering, done: 10, reason: nil)
        #expect(ledger.entry(offer.id) == offer, "Only a claim can start work")

        #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0)))
        ledger.finish(id: offer.id, phase: .delivering, done: 100, reason: nil)
        #expect(ledger.entry(offer.id)?.phase == .delivering)
        ledger.finish(id: offer.id, phase: .unknown, done: 100, reason: nil)
        ledger.finish(id: offer.id, phase: .delivering, done: 200, reason: nil)
        #expect(ledger.entry(offer.id)?.phase == .unknown)
        #expect(ledger.entry(offer.id)?.doneCentiunits == 100)

        ledger.finish(id: offer.id, phase: .delivered, done: 420, reason: nil)
        let delivered = ledger.entry(offer.id)
        #expect(delivered?.phase == .delivered, "Not sure can turn into what really happened")
        for phase: WatchBolus.Phase in [.offered, .working, .delivering, .unknown, .refused] {
            ledger.finish(id: offer.id, phase: phase, done: 0, reason: .pumpBusy)
            #expect(ledger.entry(offer.id) == delivered)
        }
    }

    @Test("An unused offer can be closed, and then never claimed") func finishClosesAnOffer() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        ledger.finish(id: offer.id, phase: .refused, done: 0, reason: .pumpBusy)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .used)
        #expect(openLedger().claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .used)
    }

    @Test("The true outcome shows even if it can't be written") func unsavedFinishStillShows() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0)))
        try makeUnwritable()
        ledger.finish(id: offer.id, phase: .delivered, done: 420, reason: nil)
        #expect(ledger.entry(offer.id)?.phase == .delivered)
        #expect(ledger.entry(offer.id)?.doneCentiunits == 420)
    }

    /// Nothing was given, and the offer can't be used any more: "refused, expired" says both.
    private func expectClosed(_ offer: WatchBolus.Entry, in ledger: WatchBolusLedger) {
        #expect(ledger.entry(offer.id)?.phase == .refused)
        #expect(ledger.entry(offer.id)?.reason == .expired)
        #expect(ledger.entry(offer.id)?.doneCentiunits == 0)
        #expect(ledger.claim(id: offer.id, grams: offer.grams, centiunits: offer.centiunits, waited: 0) == .used)
    }

    @Test("A new offer closes the older unused one") func newOfferClosesOlder() throws {
        let ledger = openLedger()
        let used = try #require(ledger.offer(grams: 20, centiunits: 200))
        #expect(isClaimed(ledger.claim(id: used.id, grams: 20, centiunits: 200, waited: 0)))
        let older = try #require(ledger.offer(grams: 45, centiunits: 420))
        let newer = try #require(ledger.offer(grams: 30, centiunits: 300))

        let onDisk = try JSONDecoder().decode([WatchBolus.Entry].self, from: Data(contentsOf: file))
        #expect(onDisk.first { $0.id == older.id }?.phase == .refused, "Closed in the same write as the new offer")

        expectClosed(older, in: ledger)
        #expect(ledger.entry(used.id)?.phase == .working, "A dose under way is untouched")
        #expect(isClaimed(ledger.claim(id: newer.id, grams: 30, centiunits: 300, waited: 0)))
    }

    @Test("A new offer that can't be written leaves the older one as it was") func failedOfferChangesNothing() throws {
        let ledger = openLedger()
        let older = try #require(ledger.offer(grams: 45, centiunits: 420))
        try makeUnwritable()
        #expect(ledger.offer(grams: 30, centiunits: 300) == nil)
        #expect(ledger.entry(older.id) == older)

        try makeFolder()
        now += 60
        #expect(ledger.claim(id: older.id, grams: 45, centiunits: 420, waited: 60) == .expired, "Its 60 seconds did not start again")
    }

    @Test("An unused offer doesn't survive a restart") func restartClosesUnusedOffers() throws {
        let offer = try #require(openLedger().offer(grams: 45, centiunits: 420))
        let restarted = openLedger()
        expectClosed(offer, in: restarted)
        #expect(restarted.offer(grams: 45, centiunits: 420) != nil)
    }

    @Test("A claim that wasn't saved can't be used after a restart") func unsavedClaimIsDeadAfterRestart() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        let saved = try Data(contentsOf: file)
        try makeUnwritable()
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .notSaved)

        // The file still says "offered", as it did before the failed write.
        try makeFolder()
        try saved.write(to: file)
        expectClosed(offer, in: openLedger())
    }

    @Test("Closing at a restart holds when the file can't be written") func restartCloseNeedsNoWrite() throws {
        let offer = try #require(openLedger().offer(grams: 45, centiunits: 420))
        let restarted = openLedger()
        #expect(restarted.entry(offer.id) != nil, "The file has been read")
        try makeUnwritable()
        expectClosed(offer, in: restarted)
        #expect(restarted.offer(grams: 30, centiunits: 300) == nil)
        try makeFolder()
        expectClosed(offer, in: restarted)
    }

    /// In a folder that can be written but not read, the file is replaced but the change can't be forced to storage.
    @Test("A claim that may not survive a power cut is refused", .enabled(if: getuid() != 0)) func unflushedClaimIsRefused() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .notSaved)
        #expect(ledger.offer(grams: 30, centiunits: 300) == nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .used)
    }

    @Test("A dose that isn't settled is never dropped for its age") func keepsUnsettledDoses() throws {
        let ledger = openLedger()
        func claimed(then phase: WatchBolus.Phase?) throws -> WatchBolus.Entry {
            let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
            #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0)))
            if let phase { ledger.finish(id: offer.id, phase: phase, done: 0, reason: nil) }
            return offer
        }
        let working = try claimed(then: nil)
        let delivering = try claimed(then: .delivering)
        let unknown = try claimed(then: .unknown)
        let stopped = try claimed(then: .stopped)

        now += 48 * 3600
        #expect(ledger.offer(grams: 30, centiunits: 300) != nil)
        #expect(ledger.entry(working.id)?.phase == .working)
        #expect(ledger.entry(delivering.id)?.phase == .delivering)
        #expect(ledger.entry(unknown.id)?.phase == .unknown)
        #expect(ledger.entry(stopped.id) == nil)
        #expect(openLedger().entry(working.id)?.phase == .unknown)
    }

    @Test("Once insulin is going in, the outcome can't say it wasn't") func deliveringCannotBecomeNotGiven() throws {
        let ledger = openLedger()
        func delivering() throws -> String {
            let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
            #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0)))
            ledger.finish(id: offer.id, phase: .delivering, done: 100, reason: nil)
            return offer.id
        }
        for phase: WatchBolus.Phase in [.offered, .working, .refused, .carbsOnly, .carbsNotBolus] {
            let id = try delivering()
            ledger.finish(id: id, phase: phase, done: 0, reason: .pumpBusy)
            #expect(ledger.entry(id)?.phase == .delivering, "\(phase)")
            #expect(ledger.entry(id)?.doneCentiunits == 100)
        }
        for phase: WatchBolus.Phase in [.delivering, .delivered, .stopped, .endedEarly, .unknown] {
            let id = try delivering()
            ledger.finish(id: id, phase: phase, done: 200, reason: nil)
            #expect(ledger.entry(id)?.phase == phase)
            #expect(ledger.entry(id)?.doneCentiunits == 200)
        }
    }

    @Test("When the pump answered is kept, and files from before that still work") func remembersTheAnswer() throws {
        let ledger = openLedger()
        let id = try #require(ledger.offer(grams: 45, centiunits: 420)).id
        _ = ledger.claim(id: id, grams: 45, centiunits: 420, waited: 0)
        let answeredAt = now.addingTimeInterval(5)
        ledger.finish(id: id, phase: .delivering, done: 0, reason: nil, answeredAt: answeredAt)
        ledger.finish(id: id, phase: .unknown, done: 0, reason: nil)
        #expect(ledger.entry(id)?.answeredAt == answeredAt, "Not lost when the outcome is recorded")
        #expect(openLedger().entry(id)?.answeredAt == answeredAt)

        let old = #"[{"id":"old","grams":45,"offeredAt":0,"centiunits":420,"doneCentiunits":0,"phase":"unknown"}]"#
        try Data(old.utf8).write(to: file)
        let entry = try #require(openLedger().entry("old"))
        #expect(entry.phase == .unknown)
        #expect(entry.answeredAt == nil)
    }

    @Test("Entries are kept for 24 hours") func keepsADay() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        now += 24 * 3600 - 1
        #expect(ledger.offer(grams: 30, centiunits: 300) != nil)
        #expect(openLedger().entry(offer.id) != nil)
        now += 1
        #expect(ledger.offer(grams: 30, centiunits: 300) != nil)
        #expect(openLedger().entry(offer.id) == nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420, waited: 0) == .notFound)
    }
}

/// A pretend pump, storage and clock. It notes each call that matters, in order.
/// The `during…` hooks run in the middle of a call, to act out what can happen while the service is waiting.
private final class FakeBeta: @unchecked Sendable {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date
    var status: WatchBolusStatus
    var suggestion = WatchBolusSuggestion.units(4.2)
    var checkResult: WatchBolus.Reason?
    var carbsFail = false
    var enactResult = WatchBolusEnact.accepted
    var cancelResult = true
    /// What the pump's history says the dose delivered.
    var historyAnswer: Int?
    var pumpIsBolusing = false

    var duringSuggest: () async -> Void = {}
    var duringCheck: () async -> Void = {}
    var duringSaveCarbs: () async -> Void = {}
    /// Before the pump is asked, as while past boluses are read.
    var beforePump: () async -> Void = {}
    var duringEnact: () async -> Void = {}
    var duringCancel: () async -> Void = {}
    var duringHistory: () async -> Void = {}
    var duringPause: () async -> Void = {}

    private let lock = NSLock()
    private var recordedCalls: [String] = []
    private(set) var enactedUnits: [Decimal] = []
    private(set) var savedGrams: [Int] = []
    /// The doses the pump's history was asked about.
    private(set) var historyAsks: [WatchBolus.Entry] = []

    init() {
        now = start
        status = WatchBolusStatus(
            glucose: 140, glucoseDate: start.addingTimeInterval(-90), trend: "Flat", mmol: true, iob: 1.25,
            loopDate: start.addingTimeInterval(-120), step: 0.05, maxBolus: 10, maxCarbs: 250, allowed: true, pumpBusy: false
        )
    }

    var calls: [String] { lock.withLock { recordedCalls } }
    func forgetCalls() { lock.withLock { recordedCalls = [] } }
    private func record(_ call: String) { lock.withLock { recordedCalls.append(call) } }

    var actions: WatchBolusActions {
        WatchBolusActions(
            status: { self.status },
            suggest: { _ in
                self.record("suggest")
                await self.duringSuggest()
                return self.suggestion
            },
            check: { _ in
                self.record("check")
                await self.duringCheck()
                return self.checkResult
            },
            saveCarbs: { grams in
                self.record("saveCarbs")
                self.lock.withLock { self.savedGrams.append(grams) }
                await self.duringSaveCarbs()
                if self.carbsFail { throw CocoaError(.fileWriteUnknown) }
            },
            enact: { units, mayStart in
                await self.beforePump()
                guard mayStart() else { return .refused(.expired) }
                self.record("enact")
                self.lock.withLock { self.enactedUnits.append(units) }
                await self.duringEnact()
                return self.enactResult
            },
            cancel: {
                self.record("cancel")
                await self.duringCancel()
                return self.cancelResult
            },
            finishedDose: { entry in
                self.lock.withLock { self.historyAsks.append(entry) }
                await self.duringHistory()
                return self.historyAnswer
            },
            pumpIsBolusing: { self.pumpIsBolusing }
        )
    }

    /// Stands in for really waiting.
    func pause(_ seconds: TimeInterval) async {
        now += seconds
        await duringPause()
    }
}

@Suite("Watch bolus: rules") final class WatchBolusServiceTests {
    private let folder: URL
    private let beta = FakeBeta()
    private let ledger: WatchBolusLedger
    private let service: WatchBolusService

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let beta = self.beta
        ledger = WatchBolusLedger(file: folder.appendingPathComponent("ledger.json"), now: { beta.now })
        service = WatchBolusService(ledger: ledger, actions: beta.actions, now: { beta.now }, pause: beta.pause)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// The parts of a reply the tests look at.
    private struct Reply: Equatable {
        var state: String?
        var why: String?
        var done: Int?

        init(_ message: [String: Any]?) {
            state = (message?["s"] ?? message?["t"]) as? String
            why = message?["why"] as? String
            done = message?["done"] as? Int
        }

        init(_ state: String, why: String? = nil, done: Int? = 0) {
            self.state = state
            self.why = why
            self.done = done
        }

        static func no(_ why: String) -> Reply { Reply("no", why: why, done: nil) }
    }

    /// Every request must get exactly one answer.
    private func message(_ request: WatchBolus.Request) async -> [String: Any]? {
        nonisolated(unsafe) var replies: [[String: Any]] = []
        await service.handle(request) { replies.append($0) }
        #expect(replies.count == 1)
        return replies.first
    }

    private func send(_ request: WatchBolus.Request) async -> Reply { Reply(await message(request)) }

    private func progress(_ fraction: Decimal?) async -> Reply? {
        nonisolated(unsafe) var replies: [[String: Any]] = []
        await service.progress(fraction) { replies.append($0) }
        #expect(replies.count <= 1)
        return replies.first.map { Reply($0) }
    }

    /// Makes an offer straight in the ledger, so that only the `give` is being tested.
    private func offer(grams: Int = 45, centiunits: Int = 420) throws -> String {
        try #require(ledger.offer(grams: grams, centiunits: centiunits)).id
    }

    private func give(_ id: String, grams: Int = 45, centiunits: Int = 420, waited: Int? = 0) async -> Reply {
        await send(.give(id: id, grams: grams, centiunits: centiunits, waited: waited))
    }

    private func startDose() async throws -> String {
        let id = try offer()
        #expect(await give(id) == Reply("delivering"))
        beta.forgetCalls()
        return id
    }

    // MARK: Giving

    @Test("A dose is checked, then carbs are saved, then the pump is told") func giveRunsInOrder() async throws {
        let id = try offer()
        #expect(await give(id) == Reply("delivering"))
        #expect(beta.calls == ["check", "saveCarbs", "enact"])
        #expect(beta.savedGrams == [45])
        #expect(beta.enactedUnits == [Decimal(string: "4.2")!])
        #expect(ledger.entry(id)?.phase == .delivering)
    }

    @Test("The offer is used up before any check runs") func claimComesFirst() async throws {
        let id = try offer()
        beta.duringCheck = { #expect(self.ledger.entry(id)?.phase == .working) }
        _ = await give(id)
        #expect(beta.calls.contains("check"))
    }

    @Test("If any check fails, no carbs are saved and nothing is given", arguments: [
        WatchBolus.Reason.off, .oldGlucose, .noLoop, .noData, .maxCarbs, .maxBolus, .maxIOB, .recentBolus, .pumpBusy,
        .unconfirmed
    ]) func failedChecksTouchNothing(reason: WatchBolus.Reason) async throws {
        switch reason {
        case .off: beta.status.allowed = false
        case .oldGlucose: beta.status.glucoseDate = beta.start.addingTimeInterval(-601)
        case .noLoop: beta.status.loopDate = beta.start.addingTimeInterval(-901)
        case .noData: beta.status.iob = nil
        case .maxCarbs: beta.status.maxCarbs = 44
        case .pumpBusy: beta.status.pumpBusy = true
        default: beta.checkResult = reason
        }
        let id = try offer()
        #expect(await give(id) == Reply("refused", why: reason.rawValue))
        #expect(!beta.calls.contains("saveCarbs"))
        #expect(!beta.calls.contains("enact"))
        #expect(ledger.entry(id)?.phase == .refused, "Recorded, not only replied")
        #expect(ledger.entry(id)?.reason == reason)

        // Putting it right doesn't bring the offer back.
        beta.status = FakeBeta().status
        beta.checkResult = nil
        #expect(await give(id) == Reply("refused", why: reason.rawValue))
        #expect(!beta.calls.contains("enact"))
    }

    @Test("Any missing figure means no dose") func missingDataRefuses() async throws {
        let good = beta.status
        let breakages: [(inout WatchBolusStatus) -> Void] = [
            { $0.glucose = nil }, { $0.glucoseDate = nil }, { $0.iob = nil }, { $0.step = 0 }
        ]
        for breakIt in breakages {
            beta.status = good
            breakIt(&beta.status)
            #expect(await give(try offer()) == Reply("refused", why: "noData"))
        }
        #expect(beta.calls.isEmpty)
    }

    @Test("Glucose can be 10 minutes old, or up to a minute ahead") func glucoseAgeLimit() async throws {
        for (age, isAllowed) in [(600, true), (601, false), (-60, true), (-61, false)] {
            let fresh = try WatchBolusServiceTests()
            fresh.beta.status.glucoseDate = fresh.beta.start.addingTimeInterval(-TimeInterval(age))
            let expected = isAllowed ? Reply("delivering") : Reply("refused", why: "oldGlucose")
            #expect(await fresh.give(try fresh.offer()) == expected, "age \(age)")
            #expect(fresh.beta.calls.contains("enact") == isAllowed)
        }
    }

    @Test("A dose confirmed too late does nothing") func lateGiveDoesNothing() async throws {
        let id = try offer()
        beta.now += 60
        #expect(await give(id, waited: 60) == Reply("refused", why: "expired"))
        #expect(await give(id, waited: 60) == Reply("refused", why: "expired"))
        #expect(beta.calls.isEmpty)
    }

    /// By then the watch says "Not sure", and the user may be giving the bolus by hand.
    @Test("A give that was held up on its way does nothing, and is answered") func heldUpGiveDoesNothing() async throws {
        for (delay, waited) in [(16, 5), (5, nil), (5, 8)] as [(TimeInterval, Int?)] {
            let id = try offer()
            beta.now += delay
            #expect(await give(id, waited: waited) == Reply("refused", why: "expired"))
            #expect(await give(id, waited: 5) == Reply("refused", why: "expired"), "A better copy doesn't bring it back")
        }
        #expect(beta.calls.isEmpty)

        let id = try offer()
        beta.now += 15
        #expect(await give(id, waited: 5) == Reply("delivering"), "10 seconds is still in time")
    }

    @Test("A late copy of a give that worked reports its dose, whatever its wait") func lateRepeatReportsTheDose() async throws {
        let id = try await startDose()
        _ = await progress(0.43)
        beta.now += 40
        for waited in [0, nil, 500] {
            #expect(await give(id, waited: waited) == Reply("delivering", done: 180))
        }
        _ = await progress(1)
        #expect(await give(id, waited: nil) == Reply("delivered", done: 420))
        #expect(beta.calls.isEmpty)
        #expect(beta.enactedUnits.count == 1)
    }

    /// The watch asks after 5 seconds without an answer, which can be at any point in the work.
    @Test("Asking about a dose being worked on says 'working', and changes nothing") func outcomeDuringGive() async throws {
        let id = try offer()
        nonisolated(unsafe) var answers: [Reply] = []
        let ask = { answers.append(await self.send(.outcome(id: id))) }
        beta.duringCheck = ask
        beta.duringSaveCarbs = ask
        beta.beforePump = ask
        beta.duringEnact = ask
        #expect(await give(id) == Reply("delivering"))
        #expect(answers == Array(repeating: Reply("working"), count: 4))
        #expect(beta.calls == ["check", "saveCarbs", "enact"])
        #expect(beta.historyAsks.isEmpty)
        #expect(await progress(1) == Reply("delivered", done: 420))
    }

    @Test("The same message twice gives one dose") func repeatedGiveDosesOnce() async throws {
        let id = try offer()
        // The copy arrives while the first is still being worked on.
        beta.duringSaveCarbs = { #expect(await self.give(id) == Reply("working")) }
        #expect(await give(id) == Reply("delivering"))
        _ = await progress(0.43)
        #expect(await give(id) == Reply("delivering", done: 180), "A repeat reports the first one's live figure")
        #expect(beta.calls == ["check", "saveCarbs", "enact"])
    }

    @Test("Twenty copies at once give one dose") func twentyGivesAtOnce() async throws {
        let id = try offer()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 20 {
                group.addTask { await self.service.handle(.give(id: id, grams: 45, centiunits: 420, waited: 0)) { _ in } }
            }
        }
        #expect(beta.calls == ["check", "saveCarbs", "enact"])
    }

    @Test("Wrong grams or an unknown offer isn't found") func unknownOfferIsNotFound() async throws {
        let id = try offer()
        #expect(await give(id, grams: 60) == Reply("notFound", done: nil))
        #expect(await give("nope") == Reply("notFound", done: nil))
        #expect(beta.calls.isEmpty)
    }

    @Test("If the offer can't be marked as used, nothing is given") func unsavedClaimRefuses() async throws {
        let id = try offer()
        try FileManager.default.removeItem(at: folder)
        #expect(await give(id) == Reply("refused", why: "saveFailed"))
        #expect(await send(.offer(grams: 45)) == .no("saveFailed"))
        #expect(!beta.calls.contains("enact"))
        #expect(!beta.calls.contains("saveCarbs"))
    }

    /// A folder in the file's place can't be read as a file, whoever runs the tests.
    @Test("If past doses can't be read, the answer isn't 'refused'") func unreadableLedgerIsNotSure() async throws {
        let id = try offer()
        #expect(await give(id) == Reply("delivering"))
        beta.forgetCalls()
        let file = folder.appendingPathComponent("ledger.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        let beta = self.beta
        let restarted = WatchBolusService(
            ledger: WatchBolusLedger(file: file, now: { beta.now }), actions: beta.actions, now: { beta.now }
        )
        nonisolated(unsafe) var replies: [Reply] = []
        await restarted.handle(.give(id: id, grams: 45, centiunits: 420, waited: 0)) { replies.append(Reply($0)) }
        #expect(replies == [Reply("notFound", done: nil)])
        #expect(beta.calls.isEmpty)
    }

    @Test("Glucose that grows old during the checks stops the dose") func giveRechecksGlucose() async throws {
        beta.status.glucoseDate = beta.start.addingTimeInterval(-600)
        beta.duringCheck = { self.beta.now += 1 }
        #expect(await give(try offer()) == Reply("refused", why: "oldGlucose"))
        #expect(beta.calls == ["check"])
    }

    @Test("Max bolus holds even if the safety checks let it through") func maxBolusIsCheckedTwice() async throws {
        beta.status.maxBolus = 4
        #expect(await give(try offer()) == Reply("refused", why: "maxBolus"))
        #expect(beta.calls.isEmpty)
        #expect(await give(try offer(), centiunits: 400) == Reply("delivering"), "Exactly the maximum is allowed")
    }

    @Test("If carbs can't be saved, no bolus is given") func carbsFailStopsBolus() async throws {
        beta.carbsFail = true
        #expect(await give(try offer()) == Reply("refused", why: "saveFailed"))
        #expect(beta.calls == ["check", "saveCarbs"])
    }

    @Test("If the pump says no after carbs were saved, the reply says so") func pumpRefusesAfterCarbs() async throws {
        beta.enactResult = .refused(.pumpBusy)
        #expect(await give(try offer()) == Reply("carbsNotBolus", why: "pumpBusy"))
        #expect(await give(try offer(grams: 0), grams: 0) == Reply("refused", why: "pumpBusy"))
        #expect(beta.savedGrams == [45])
        beta.enactResult = .refused(.recentBolus)
        #expect(await give(try offer()) == Reply("carbsNotBolus", why: "recentBolus"))
    }

    @Test("If the pump may have started, the answer is unknown") func pumpErrorIsUnknown() async throws {
        beta.enactResult = .unknown
        let id = try offer()
        #expect(await give(id) == Reply("unknown"))
        #expect(await give(try offer(grams: 0), grams: 0) == Reply("unknown"))
        #expect(await give(id) == Reply("unknown"))
        #expect(beta.enactedUnits.count == 2)
    }

    @Test("A dose of 0 only logs carbs") func zeroUnitsLogsCarbsOnly() async throws {
        #expect(await give(try offer(), centiunits: 0) == Reply("carbsOnly"))
        #expect(beta.calls == ["saveCarbs"])
        #expect(await give(try offer(grams: 0), grams: 0, centiunits: 0) == Reply("refused", why: "badRequest"))
        #expect(beta.calls == ["saveCarbs"])
    }

    @Test("A dose the pump can't give exactly is refused, not rounded") func doseMustFitTheStep() async throws {
        #expect(await give(try offer(), centiunits: 423) == Reply("refused", why: "badRequest"))
        #expect(beta.calls.isEmpty)
        // A step that came from a Double carries a trace of error, which must not matter.
        beta.status.step = Decimal(string: "0.05000000000000001")!
        #expect(await give(try offer(), centiunits: 425) == Reply("delivering"))
    }

    // MARK: Being held up part way

    @Test("Held up before the carbs are saved: nothing happens", arguments: [25, 600, -1]) func lateBeforeCarbs(
        delay: TimeInterval
    ) async throws {
        beta.duringCheck = { self.beta.now += delay }
        #expect(await give(try offer()) == Reply("refused", why: "expired"))
        #expect(beta.calls == ["check"])
    }

    @Test("Held up while the carbs are saved: no bolus, and the reply says so", arguments: [25, 600, -1]) func lateBeforePump(
        delay: TimeInterval
    ) async throws {
        beta.duringSaveCarbs = { self.beta.now += delay }
        #expect(await give(try offer()) == Reply("carbsNotBolus", why: "expired"))
        #expect(beta.calls == ["check", "saveCarbs"])
    }

    @Test("Held up with no carbs: refused") func lateWithoutCarbs() async throws {
        beta.duringCheck = { self.beta.now += 25 }
        #expect(await give(try offer(grams: 0), grams: 0) == Reply("refused", why: "expired"))
        #expect(beta.calls == ["check"])
    }

    @Test("Held up at the last moment before the pump: no bolus", arguments: [25, 600, -1]) func lateAtThePump(
        delay: TimeInterval
    ) async throws {
        beta.beforePump = { self.beta.now += delay }
        let id = try offer()
        #expect(await give(id) == Reply("carbsNotBolus", why: "expired"))
        #expect(ledger.entry(id)?.reason == .expired)
        #expect(!beta.calls.contains("enact"))
    }

    @Test("Just inside the time limit still works") func justInTime() async throws {
        beta.duringSaveCarbs = { self.beta.now += 24 }
        #expect(await give(try offer()) == Reply("delivering"))
    }

    // MARK: Progress

    @Test("Progress ends as delivered or ended early") func progressEnds() async throws {
        let full = try await startDose()
        #expect(await progress(0.43) == Reply("delivering", done: 180))
        #expect(await progress(1) == Reply("delivered", done: 420))
        #expect(await progress(nil) == nil)
        #expect(ledger.entry(full)?.doneCentiunits == 420)

        let short = try await startDose()
        #expect(await progress(0.43) == Reply("delivering", done: 180))
        #expect(await send(.outcome(id: short)) == Reply("delivering", done: 180))
        #expect(ledger.entry(short)?.doneCentiunits == 0, "Progress isn't written to storage")
        beta.historyAnswer = 180
        #expect(await progress(nil) == Reply("endedEarly", done: 180))
        #expect(ledger.entry(short)?.doneCentiunits == 180)

        beta.historyAnswer = nil
        _ = try await startDose()
        _ = await progress(0.43)
        #expect(await progress(nil) == Reply("unknown", done: 180), "Progress alone can't say it ended early")
    }

    @Test("A trace of rounding error still counts as complete") func nearlyOneIsComplete() async throws {
        _ = try await startDose()
        #expect(await progress(Decimal(string: "0.9999999999999998")!) == Reply("delivered", done: 420))
    }

    @Test("An idle pump's nil doesn't end a dose that hasn't shown progress") func firstNilIsIgnored() async throws {
        let id = try await startDose()
        #expect(await progress(nil) == nil)
        #expect(await send(.outcome(id: id)) == Reply("delivering"))
        #expect(await progress(0.5) == Reply("delivering", done: 210))
    }

    @Test("A dose that vanishes at 0 is unknown, not 'none given'") func endingAtZeroIsUnknown() async throws {
        _ = try await startDose()
        #expect(await progress(0) == Reply("delivering"))
        #expect(await progress(nil) == Reply("unknown"))
    }

    @Test("Progress with no dose of ours is ignored") func otherProgressIsIgnored() async throws {
        #expect(await progress(0.5) == nil)
        #expect(await progress(nil) == nil)
        // The loop's own bolus, before the pump has been asked for ours.
        beta.duringSaveCarbs = {
            #expect(await self.progress(0.9) == nil)
            #expect(await self.progress(1) == nil)
            #expect(await self.progress(nil) == nil)
        }
        #expect(await give(try offer()) == Reply("delivering"))
    }

    @Test("Progress that arrives before the pump's answer isn't lost") func earlyProgressIsKept() async throws {
        beta.duringEnact = { #expect(await self.progress(0.43) == nil) }
        #expect(await give(try offer()) == Reply("delivering", done: 180))
        #expect(await progress(nil) == Reply("unknown", done: 180))

        beta.duringEnact = {
            _ = await self.progress(0.43)
            _ = await self.progress(1)
            _ = await self.progress(nil)
        }
        #expect(await give(try offer()) == Reply("delivered", done: 420))

        beta.duringEnact = {
            _ = await self.progress(0.43)
            _ = await self.progress(nil)
        }
        #expect(await give(try offer()) == Reply("unknown", done: 180))
    }

    @Test("Another bolus finishing just before ours starts isn't taken for ours") func earlierBolusIsNotOurs() async throws {
        beta.duringEnact = {
            _ = await self.progress(1)
            _ = await self.progress(nil)
            _ = await self.progress(0)
        }
        #expect(await give(try offer()) == Reply("delivering"))
        #expect(await progress(1) == Reply("delivered", done: 420))
    }

    @Test("The pump's own answer beats any progress seen") func refusalBeatsProgress() async throws {
        beta.duringEnact = {
            _ = await self.progress(1)
            _ = await self.progress(nil)
        }
        beta.enactResult = .refused(.pumpBusy)
        #expect(await give(try offer()) == Reply("carbsNotBolus", why: "pumpBusy"))
        beta.enactResult = .unknown
        #expect(await give(try offer()) == Reply("unknown"))
    }

    // MARK: Stopping

    @Test("Stop only stops its own dose") func stopOnlyStopsItsOwnDose() async throws {
        let finished = try await startDose()
        _ = await progress(1)
        let id = try await startDose()
        _ = await progress(0.43)

        #expect(await send(.stop(id: "nope")) == Reply("notFound", done: nil))
        #expect(await send(.stop(id: finished)) == Reply("delivered", done: 420))
        #expect(beta.calls.isEmpty)

        beta.cancelResult = false
        #expect(await send(.stop(id: id)) == Reply("delivering", done: 180))
        beta.cancelResult = true
        #expect(await send(.stop(id: id)) == Reply("stopped", done: 180))
        #expect(await send(.stop(id: id)) == Reply("stopped", done: 180))
        #expect(beta.calls == ["cancel", "cancel"])
        #expect(await progress(nil) == nil)
    }

    @Test("Stop does nothing before the pump has accepted the dose") func stopBeforeAcceptedDoesNotCancel() async throws {
        let id = try offer()
        beta.duringSaveCarbs = { #expect(await self.send(.stop(id: id)) == Reply("working")) }
        #expect(await give(id) == Reply("delivering"))
        #expect(!beta.calls.contains("cancel"))
    }

    @Test("The dose may end by itself while it is being stopped") func endsWhileStopping() async throws {
        let full = try await startDose()
        beta.duringCancel = { #expect(await self.progress(1) == Reply("delivered", done: 420)) }
        #expect(await send(.stop(id: full)) == Reply("delivered", done: 420))

        // Stopping is what ends the progress here, so it isn't "ended early".
        let stopped = try await startDose()
        _ = await progress(0.43)
        beta.duringCancel = { _ = await self.progress(nil) }
        #expect(await send(.stop(id: stopped)) == Reply("stopped", done: 180))
    }

    /// Beta clears its progress after a cancel that failed too, while the pump carries on.
    @Test("After a failed stop, the dose can be stopped again while the pump is bolusing", arguments: [false, true])
    func failedStopCanBeRetried(quietComesFirst: Bool) async throws {
        let id = try await startDose()
        beta.pumpIsBolusing = true
        _ = await progress(0.43)
        beta.cancelResult = false
        if quietComesFirst {
            beta.duringCancel = { #expect(await self.progress(nil) == Reply("delivering", done: 180)) }
        }
        #expect(await send(.stop(id: id)) == Reply("delivering", done: 180))
        beta.duringCancel = {}
        if !quietComesFirst { #expect(await progress(nil) == Reply("delivering", done: 180)) }
        #expect(beta.historyAsks.isEmpty)

        beta.cancelResult = true
        #expect(await send(.stop(id: id)) == Reply("stopped", done: 180))
        #expect(beta.calls == ["cancel", "cancel"])
    }

    @Test("After a failed stop, an idle pump settles the dose") func failedStopThenIdle() async throws {
        let id = try await startDose()
        _ = await progress(0.43)
        beta.cancelResult = false
        beta.duringCancel = { _ = await self.progress(nil) }
        #expect(await send(.stop(id: id)) == Reply("unknown", done: 180))
    }

    @Test("Going quiet while the pump is bolusing doesn't end the dose") func strayQuiet() async throws {
        let id = try await startDose()
        beta.pumpIsBolusing = true
        _ = await progress(0.43)
        #expect(await progress(nil) == Reply("delivering", done: 180))
        #expect(await progress(0.5) == Reply("delivering", done: 210), "Its progress goes on")
        #expect(await progress(nil) == Reply("delivering", done: 210))

        // No more progress: only the pump itself can show that it is over.
        beta.now += 15
        #expect(await look(id) == (true, nil))
        beta.pumpIsBolusing = false
        #expect(await look(id) == (true, nil))
        beta.now += 10
        beta.historyAnswer = 420
        #expect(await look(id) == (false, Reply("delivered", done: 420)))
    }

    @Test("Progress that falls back is another bolus's") func fallingProgressIsNotOurs() async throws {
        let id = try await startDose()
        beta.pumpIsBolusing = true
        _ = await progress(0.43)
        _ = await progress(nil)
        #expect(await progress(0) == nil)
        #expect(await progress(1) == nil, "A small bolus finishing must not count as ours")
        #expect(await send(.outcome(id: id)) == Reply("delivering", done: 180))
        beta.pumpIsBolusing = false
        #expect(await progress(nil) == Reply("unknown", done: 180))

        // Stopping that other bolus says nothing about how much of ours went in.
        let second = try await startDose()
        _ = await progress(0.43)
        _ = await progress(0)
        #expect(await send(.stop(id: second)) == Reply("unknown", done: 180))
    }

    @Test("Stopping without recent progress is unknown", arguments: [nil, 0, 11, 300, -1]) func stopNeedsRecentProgress(
        age: TimeInterval?
    ) async throws {
        let id = try await startDose()
        if let age {
            // An age of 0 stands for progress that never got past 0.
            _ = await progress(age == 0 ? 0 : 0.43)
            // The time passes while cancelling: what counts is when the cancel succeeds.
            beta.duringCancel = { self.beta.now += age }
        }
        let done = age == nil || age == 0 ? 0 : 180
        #expect(await send(.stop(id: id)) == Reply("unknown", done: done))
        #expect(ledger.entry(id)?.phase == .unknown)
    }

    @Test("Progress up to 10 seconds old is recent enough") func recentProgressIsTrusted() async throws {
        let stopped = try await startDose()
        _ = await progress(0.43)
        beta.now += 10
        #expect(await send(.stop(id: stopped)) == Reply("stopped", done: 180))

    }

    @Test("Pressing stop twice cancels once") func secondStopWaits() async throws {
        let id = try await startDose()
        _ = await progress(0.43)
        beta.duringCancel = { #expect(await self.send(.stop(id: id)) == Reply("delivering", done: 180)) }
        #expect(await send(.stop(id: id)) == Reply("stopped", done: 180))
        #expect(beta.calls == ["cancel"])
    }

    // MARK: Asking the pump's history

    @Test("If progress is cut off, the pump's history says how the dose ended") func historySettlesACutOffDose() async throws {
        // Progress stopped long ago, because iOS had suspended Beta.
        for (answer, expected) in [
            (420, Reply("delivered", done: 420)), (425, Reply("delivered", done: 425)), (300, Reply("endedEarly", done: 300)),
            (0, Reply("unknown", done: 180)), (nil, Reply("unknown", done: 180))
        ] {
            beta.now = beta.start
            beta.historyAnswer = answer
            let id = try await startDose()
            _ = await progress(0.43)
            beta.now += 300
            #expect(await progress(nil) == expected)
            #expect(beta.historyAsks.last?.id == id)
            #expect(beta.historyAsks.last?.centiunits == 420)
            #expect(ledger.entry(id)?.doneCentiunits == expected.done)
        }
    }

    @Test("A dose seen to finish doesn't need the history") func fullProgressSkipsHistory() async throws {
        beta.historyAnswer = 100
        _ = try await startDose()
        #expect(await progress(1) == Reply("delivered", done: 420))
        #expect(beta.historyAsks.isEmpty)
    }

    @Test("The history is asked again until it has the dose") func historyComesLate() async throws {
        let id = try await startDose()
        _ = await progress(0.97)
        beta.duringHistory = { if self.beta.historyAsks.count == 3 { self.beta.historyAnswer = 420 } }
        #expect(await progress(nil) == Reply("delivered", done: 420))
        #expect(beta.historyAsks.count == 3)
        #expect(ledger.entry(id)?.phase == .delivered)
    }

    @Test("If the history stays silent the dose is unknown, until a later ask") func historyComesTooLate() async throws {
        let id = try await startDose()
        _ = await progress(0.97)
        let start = beta.now
        #expect(await progress(nil) == Reply("unknown", done: 405))
        #expect(beta.now.timeIntervalSince(start) == 10)
        #expect(beta.historyAsks.count == 6)
        beta.historyAnswer = 420
        #expect(await send(.outcome(id: id)) == Reply("delivered", done: 420))
    }

    @Test("Between looks at the history, other requests are answered and nothing doubles") func requestsBetweenLooks() async throws {
        let id = try await startDose()
        _ = await progress(0.43)
        beta.duringPause = {
            #expect(await self.send(.outcome(id: id)) == Reply("delivering", done: 180))
            #expect(await self.send(.stop(id: id)) == Reply("delivering", done: 180))
            #expect(await self.send(.offer(grams: 45)) == .no("pumpBusy"))
            #expect(await self.give(try! self.offer()) == Reply("refused", why: "pumpBusy"))
            #expect(await self.progress(nil) == nil)
            #expect(await self.look(id) == (true, nil))
            if self.beta.historyAsks.count == 2 { self.beta.historyAnswer = 300 }
        }
        #expect(await progress(nil) == Reply("endedEarly", done: 300))
        #expect(beta.historyAsks.count == 3)
        #expect(beta.calls.isEmpty)
    }

    @Test("A stop waits for its amount too, unless the dose finishes first") func stopLooksAgain() async throws {
        let id = try await startDose()
        beta.duringPause = { self.beta.historyAnswer = 200 }
        #expect(await send(.stop(id: id)) == Reply("stopped", done: 200))
        #expect(beta.historyAsks.count == 2)

        beta.historyAnswer = nil
        beta.forgetCalls()
        let second = try await startDose()
        beta.duringPause = { _ = await self.progress(1) }
        #expect(await send(.stop(id: second)) == Reply("delivered", done: 420))
        #expect(beta.historyAsks.count == 3, "No more looks once it has ended")
    }

    @Test("The record says when the pump answered") func recordsTheAnswer() async throws {
        for result in [WatchBolusEnact.accepted, .unknown] {
            beta.enactResult = result
            beta.duringEnact = { self.beta.now += 3 }
            let id = try offer()
            _ = await give(id)
            #expect(ledger.entry(id)?.answeredAt == beta.now)
            _ = await progress(1)
        }
    }

    @Test("A stopped dose gets its amount from the history") func historySettlesAStop() async throws {
        for (answer, expected) in [
            (200, Reply("stopped", done: 200)), (420, Reply("delivered", done: 420)), (0, Reply("unknown", done: 0)),
            (nil, Reply("unknown", done: 0))
        ] {
            beta.historyAnswer = answer
            #expect(await send(.stop(id: try await startDose())) == expected)
        }
        // A failed stop leaves the dose running, so there is nothing to ask yet.
        let asks = beta.historyAsks.count
        beta.cancelResult = false
        _ = await send(.stop(id: try await startDose()))
        #expect(beta.historyAsks.count == asks)
    }

    @Test("An unknown dose is looked up whenever the watch asks about it") func unknownIsLookedUp() async throws {
        beta.enactResult = .unknown
        let asks: [(String) -> WatchBolus.Request] = [
            { .outcome(id: $0) }, { .stop(id: $0) }, { .give(id: $0, grams: 45, centiunits: 420, waited: 0) }
        ]
        for ask in asks {
            let id = try offer()
            beta.historyAnswer = nil
            #expect(await give(id) == Reply("unknown"))
            #expect(await send(ask(id)) == Reply("unknown"))
            beta.historyAnswer = 0
            #expect(await send(ask(id)) == Reply("unknown"), "Never 'not given'")
            beta.historyAnswer = 300
            #expect(await send(ask(id)) == Reply("endedEarly", done: 300))
            beta.historyAnswer = 420
            let count = beta.historyAsks.count
            #expect(await send(ask(id)) == Reply("endedEarly", done: 300), "A certain outcome is final")
            #expect(beta.historyAsks.count == count)
        }
        #expect(beta.enactedUnits.count == asks.count)
        #expect(!beta.calls.contains("cancel"))
    }

    @Test("A dose cut off by a restart is looked up too") func historyAfterRestart() async throws {
        let id = try await startDose()
        let beta = self.beta
        beta.historyAnswer = 420
        let file = folder.appendingPathComponent("ledger.json")
        let restarted = WatchBolusService(
            ledger: WatchBolusLedger(file: file, now: { beta.now }), actions: beta.actions, now: { beta.now }
        )
        nonisolated(unsafe) var replies: [Reply] = []
        await restarted.handle(.outcome(id: id)) { replies.append(Reply($0)) }
        #expect(replies == [Reply("delivered", done: 420)])
    }

    @Test("An unknown entry without insulin isn't looked up") func carbsOnlyIsNotLookedUp() async throws {
        let id = try offer()
        let beta = self.beta
        beta.historyAnswer = 420
        // Beta restarts while the carbs are being saved.
        beta.duringSaveCarbs = {
            let file = self.folder.appendingPathComponent("ledger.json")
            let restarted = WatchBolusService(
                ledger: WatchBolusLedger(file: file, now: { beta.now }), actions: beta.actions, now: { beta.now }
            )
            await restarted.handle(.outcome(id: id)) { #expect(Reply($0) == Reply("unknown")) }
        }
        #expect(await give(id, centiunits: 0) == Reply("carbsOnly"))
        #expect(beta.historyAsks.isEmpty)
    }

    /// While the history is read, the service can be asked and told anything.
    @Test("Whatever arrives while the history is read, the ending is recorded once") func duringTheHistory() async throws {
        beta.historyAnswer = 300
        let id = try await startDose()
        beta.duringHistory = {
            #expect(await self.progress(nil) == nil, "A second quiet")
            #expect(await self.progress(1) == nil, "After going quiet, progress belongs to another bolus")
            #expect(await self.send(.stop(id: id)) == Reply("delivering", done: 180))
            #expect(await self.send(.offer(grams: 45)) == .no("pumpBusy"))
            #expect(await self.give(try! self.offer()) == Reply("refused", why: "pumpBusy"))
        }
        _ = await progress(0.43)
        #expect(await progress(nil) == Reply("endedEarly", done: 300))
        #expect(beta.historyAsks.count == 1)
        #expect(beta.calls.isEmpty)
        #expect(ledger.entry(id)?.phase == .endedEarly)
    }

    @Test("A dose that finishes while a stop is looked up counts as delivered") func finishesDuringStopLookup() async throws {
        let id = try await startDose()
        _ = await progress(0.43)
        beta.duringHistory = {
            #expect(await self.send(.stop(id: id)) == Reply("delivering", done: 180), "A second stop doesn't cancel again")
            #expect(await self.progress(1) == Reply("delivered", done: 420))
        }
        #expect(await send(.stop(id: id)) == Reply("delivered", done: 420))
        #expect(beta.calls == ["cancel"])
        #expect(ledger.entry(id)?.phase == .delivered)
    }

    @Test("Going quiet while a stop is looked up is part of the stop") func quietDuringStopLookup() async throws {
        let id = try await startDose()
        _ = await progress(0.43)
        beta.duringHistory = {
            self.beta.duringHistory = {}
            #expect(await self.progress(nil) == Reply("delivering", done: 180))
        }
        #expect(await send(.stop(id: id)) == Reply("stopped", done: 180))
    }

    @Test("An old lookup never touches the next dose") func lookupLeavesTheNextDoseAlone() async throws {
        let first = try await startDose()
        _ = await progress(0.43)
        nonisolated(unsafe) var second = ""
        beta.duringHistory = {
            self.beta.duringHistory = {}
            _ = await self.progress(1)
            second = try! await self.startDose()
        }
        #expect(await send(.stop(id: first)) == Reply("delivered", done: 420))
        #expect(await send(.outcome(id: second)) == Reply("delivering"), "Still under way")
        #expect(await progress(1) == Reply("delivered", done: 420))
    }

    @Test("Nor does the lookup of a silent dose") func silentLookupLeavesTheNextDoseAlone() async throws {
        let first = try await startDose()
        beta.now += 15
        _ = await look(first)
        beta.now += 10
        nonisolated(unsafe) var second = ""
        beta.duringHistory = {
            self.beta.duringHistory = {}
            _ = await self.progress(1)
            second = try! await self.startDose()
        }
        #expect(await look(first) == (false, nil))
        #expect(await send(.outcome(id: second)) == Reply("delivering"), "Still under way")
        #expect(ledger.entry(first)?.phase == .delivered)
    }

    @Test("A dose over before the pump answers is looked up as well") func historyAtAcceptance() async throws {
        beta.historyAnswer = 420
        beta.duringEnact = {
            _ = await self.progress(0.43)
            _ = await self.progress(nil)
        }
        let id = try offer()
        beta.duringHistory = { #expect(self.ledger.entry(id)?.phase == .delivering, "On storage before the wait") }
        #expect(await give(id) == Reply("delivered", done: 420))
    }

    // MARK: Doses that show no more progress

    /// Asks the service to look at the pump. `reply` is what it told the watch, if anything.
    private func look(_ id: String) async -> (isUnderWay: Bool, reply: Reply?) {
        nonisolated(unsafe) var replies: [Reply] = []
        let isUnderWay = await service.checkOnDose(id: id) { replies.append(Reply($0)) }
        #expect(replies.count <= 1)
        return (isUnderWay, replies.first)
    }

    @Test("An idle pump, seen twice, settles a silent dose") func silentDoseSettles() async throws {
        for (answer, expected) in [(nil, Reply("unknown")), (420, Reply("delivered", done: 420))] {
            beta.historyAnswer = answer
            let id = try await startDose()
            #expect(await look(id) == (true, nil), "Too soon after the pump accepted it to count")
            beta.now += 15
            #expect(await look(id) == (true, nil), "The first look that counts")
            beta.now += 9
            #expect(await look(id) == (true, nil))
            #expect(await send(.offer(grams: 45)) == .no("pumpBusy"))
            beta.now += 1
            #expect(await look(id) == (false, expected))
            #expect(await look(id) == (false, nil), "Reported once")
            #expect(await send(.offer(grams: 45)).state == "offer", "The next dose gets through")
        }
    }

    @Test("A bolusing pump starts the count again") func bolusingPumpIsNotOver() async throws {
        let id = try await startDose()
        beta.now += 15
        _ = await look(id)
        beta.now += 10
        beta.pumpIsBolusing = true
        #expect(await look(id) == (true, nil))
        beta.pumpIsBolusing = false
        beta.now += 10
        #expect(await look(id) == (true, nil))
        beta.now += 10
        #expect(await look(id) == (false, Reply("unknown")))
    }

    @Test("Setting the clock back starts the count again, and doesn't lock dosing") func looksSurviveAClockChange() async throws {
        let id = try await startDose()
        beta.now += 15
        _ = await look(id)
        beta.now -= 3600
        #expect(await look(id) == (true, nil))
        beta.now += 15
        #expect(await look(id) == (true, nil))
        beta.now += 10
        #expect(await look(id) == (false, Reply("unknown")))
    }

    @Test("Looks leave other doses, and one being stopped, alone") func looksKeepOut() async throws {
        #expect(await look("nope") == (false, nil))
        let id = try await startDose()
        _ = await progress(0.43)
        beta.duringCancel = {
            self.beta.now += 15
            _ = await self.look(id)
            self.beta.now += 10
            #expect(await self.look(id) == (true, nil))
        }
        beta.historyAnswer = 200
        #expect(await send(.stop(id: id)) == Reply("stopped", done: 200))
        #expect(await look(id) == (false, nil))
    }

    @Test("Progress arriving while a silent dose is looked up isn't lost", arguments: [1, nil] as [Decimal?])
    func progressDuringSilentLookup(fraction: Decimal?) async throws {
        let id = try await startDose()
        beta.now += 15
        _ = await look(id)
        beta.now += 10
        beta.duringHistory = {
            self.beta.duringHistory = {}
            _ = await self.progress(0.43)
            if fraction == nil {
                #expect(await self.progress(nil) == Reply("delivering", done: 180))
            } else {
                #expect(await self.progress(1) == Reply("delivered", done: 420))
            }
            #expect(await self.look(id).reply == nil, "A second look doesn't settle it again")
        }
        // A dose that finished has already been reported, so the look says nothing more.
        #expect(await look(id) == (false, fraction == nil ? Reply("unknown", done: 180) : nil))
        #expect(ledger.entry(id)?.phase == (fraction == nil ? .unknown : .delivered))
    }

    // MARK: Offers

    @Test("An offer carries the suggestion, rounded down to the pump's step") func offersTheSuggestion() async throws {
        for (suggestion, centiunits) in [("4.2", 420), ("4.249", 420), ("4.19999999999999", 420), ("0", 0), ("-1", 0), ("12", 1200)] {
            beta.suggestion = .units(Decimal(string: suggestion)!)
            let reply = await message(.offer(grams: 45))
            #expect(reply?["t"] as? String == "offer")
            #expect(reply?["cu"] as? Int == centiunits, "\(suggestion)")
            #expect(reply?["g"] as? Int == 45)
        }
        let reply = await message(.offer(grams: 45))
        let id = try #require(reply?["id"] as? String)
        #expect(await give(id) == Reply("delivering"), "The offer can be used")
    }

    @Test("No offer while a dose is under way") func noOfferWhileBusy() async throws {
        beta.duringSaveCarbs = { #expect(await self.send(.offer(grams: 45)) == .no("pumpBusy")) }
        let id = try offer()
        #expect(await give(id) == Reply("delivering"))
        #expect(await send(.offer(grams: 45)) == .no("pumpBusy"))
        #expect(!beta.calls.contains("suggest"))
        _ = await progress(1)
        #expect(await send(.offer(grams: 45)).state == "offer")

        beta.status.pumpBusy = true
        #expect(await send(.offer(grams: 45)) == .no("pumpBusy"))
    }

    @Test("No offer without what is needed to work it out") func noOfferWithoutData() async throws {
        let good = beta.status
        let cases: [(String, (inout WatchBolusStatus) -> Void)] = [
            ("oldGlucose", { $0.glucoseDate = self.beta.start.addingTimeInterval(-601) }),
            ("noLoop", { $0.loopDate = self.beta.start.addingTimeInterval(-901) }),
            ("noData", { $0.iob = nil }),
            ("noData", { $0.glucose = nil }),
            ("off", { $0.allowed = false }),
            ("maxCarbs", { $0.maxCarbs = 44 })
        ]
        for (why, breakIt) in cases {
            beta.status = good
            breakIt(&beta.status)
            #expect(await send(.offer(grams: 45)) == .no(why))
        }
        #expect(beta.calls.isEmpty)
    }

    @Test("No offer if glucose grew old while the dose was being worked out") func offerRechecksGlucose() async throws {
        beta.status.glucoseDate = beta.start.addingTimeInterval(-590)
        beta.duringSuggest = { self.beta.now += 11 }
        #expect(await send(.offer(grams: 45)) == .no("oldGlucose"))
    }

    @Test("No offer if working it out was held up", arguments: [26, 300, -1]) func lateOfferIsDropped(
        delay: TimeInterval
    ) async throws {
        // Only the unused offer shows whether a new one was stored: storing one would close it.
        let older = try offer()
        beta.duringSuggest = { self.beta.now += delay }
        #expect(await send(.offer(grams: 45)) == .no("noData"))
        #expect(ledger.entry(older)?.phase == .offered)
    }

    @Test("If the dose can't be worked out, the reply says why") func noSuggestionMeansNoOffer() async throws {
        let older = try offer()
        beta.suggestion = .none(.noData)
        #expect(await send(.offer(grams: 45)) == .no("noData"))
        #expect(ledger.entry(older)?.phase == .offered, "Nothing was stored")
    }

    @Test("A dose given while an offer is worked out spoils that offer") func giveDuringOffer() async throws {
        let id = try offer()
        beta.duringSuggest = {
            #expect(await self.give(id) == Reply("delivering"))
            #expect(await self.progress(1) == Reply("delivered", done: 420))
        }
        // Already finished, but the suggestion didn't know about it.
        #expect(await send(.offer(grams: 45)) == .no("pumpBusy"))
    }

    @Test("Two different offers never both reach the pump") func twoOffersOneDose() async throws {
        let first = try offer()
        beta.duringSaveCarbs = {
            self.beta.duringSaveCarbs = {}
            // Straight into the ledger, past the service's own refusal to offer.
            let second = try! self.offer(grams: 30, centiunits: 300)
            #expect(await self.give(second, grams: 30, centiunits: 300) == Reply("refused", why: "pumpBusy"))
        }
        #expect(await give(first) == Reply("delivering"))
        let third = try offer(grams: 20, centiunits: 200)
        #expect(await give(third, grams: 20, centiunits: 200) == Reply("refused", why: "pumpBusy"))
        #expect(beta.calls == ["check", "saveCarbs", "enact"])
        #expect(await progress(1) == Reply("delivered", done: 420), "The first dose is still followed")
    }

    // MARK: Outcome and status

    @Test("Saying 'nothing given' about an unused offer makes it true") func outcomeClosesUnusedOffer() async throws {
        for ask in [WatchBolus.Request.outcome(id:), WatchBolus.Request.stop(id:)] {
            let id = try offer()
            #expect(await send(ask(id)) == Reply("refused", why: "expired"))
            #expect(await give(id) == Reply("refused", why: "expired"))
        }
        #expect(await send(.outcome(id: "nope")) == Reply("notFound", done: nil))
        #expect(beta.calls.isEmpty)
    }

    @Test("Status shows Beta's figures and echoes the number") func statusReply() async throws {
        let reply = try #require(await message(.status(n: 7)))
        #expect(NSDictionary(dictionary: reply) == NSDictionary(dictionary: [
            "t": "status", "n": 7, "bg": 140, "trend": "Flat", "age": 90, "mmol": 1, "iob": 125,
            "step": 5, "maxcu": 1000, "maxg": 250, "ok": 1
        ]))
        _ = try await startDose()
        #expect(await message(.status(n: 8))?["why"] as? String == "pumpBusy")
    }

    @Test("The loop can be 15 minutes old; older hides its insulin on board") func loopAgeLimit() async throws {
        for (age, isAllowed) in [(900, true), (901, false), (-60, true), (-61, false)] {
            beta.status.loopDate = beta.start.addingTimeInterval(-TimeInterval(age))
            let reply = await message(.status(n: nil))
            #expect(reply?["iob"] as? Int == (isAllowed ? 125 : nil), "age \(age)")
            #expect(reply?["why"] as? String == (isAllowed ? nil : "noLoop"))
        }
        // The reason to fix first: glucose, then the loop, then insulin on board.
        beta.status.iob = nil
        #expect(await message(.status(n: nil))?["why"] as? String == "noLoop")
        beta.status.glucoseDate = beta.start.addingTimeInterval(-601)
        #expect(await message(.status(n: nil))?["why"] as? String == "oldGlucose")
    }

    @Test("Status says why dosing isn't possible") func statusSaysWhy() async throws {
        beta.status.glucoseDate = beta.start.addingTimeInterval(61)
        var reply = await message(.status(n: nil))
        #expect(reply?["ok"] as? Int == 0)
        #expect(reply?["why"] as? String == "oldGlucose")
        #expect(reply?["age"] == nil, "A reading from the future must not look brand new")

        beta.status.glucoseDate = beta.start.addingTimeInterval(30)
        reply = await message(.status(n: nil))
        #expect(reply?["age"] as? Int == 0)
        #expect(reply?["ok"] as? Int == 1)
    }
}

/// The small pure parts used by the wiring to the pump, storage and settings.
@Suite("Watch bolus: helpers") struct WatchBolusHelperTests {
    // MARK: The pump's step

    private func volumes(_ range: ClosedRange<Int>, per unit: Int) -> [Double] { range.map { Double($0) / Double(unit) } }

    @Test("The step suits every dose up to max bolus") func step() {
        let twentieths = volumes(1 ... 600, per: 20)
        #expect(WatchBolus.step(volumes: twentieths, maxBolus: 10) == Decimal(string: "0.05"))
        #expect(WatchBolus.step(volumes: volumes(1 ... 250, per: 10), maxBolus: 10) == Decimal(string: "0.1"))
        // 0.025 U can't be sent as whole hundredths.
        #expect(WatchBolus.step(volumes: volumes(1 ... 1200, per: 40), maxBolus: 10) == Decimal(string: "0.05"))

        // A Medtronic 723: finer steps for smaller doses.
        let mixed = volumes(1 ... 40, per: 40) + volumes(21 ... 200, per: 20) + volumes(101 ... 250, per: 10)
        #expect(WatchBolus.step(volumes: mixed, maxBolus: 10) == Decimal(string: "0.05"))
        #expect(WatchBolus.step(volumes: mixed, maxBolus: 12) == Decimal(string: "0.1"))

        // Worked out by adding up, so each volume carries a trace of error.
        let noisy = (1 ... 600).map { Double($0) * 0.05 }
        #expect(WatchBolus.step(volumes: noisy, maxBolus: 10) == Decimal(string: "0.05"))
    }

    @Test("If the step can't be worked out it is 0, which refuses every dose") func noStep() {
        let twentieths = volumes(1 ... 600, per: 20)
        #expect(WatchBolus.step(volumes: [], maxBolus: 10) == 0)
        #expect(WatchBolus.step(volumes: twentieths, maxBolus: 0) == 0)
        #expect(WatchBolus.step(volumes: twentieths, maxBolus: -1) == 0)
        #expect(WatchBolus.step(volumes: [.nan, .infinity, 1e300], maxBolus: 10) == 0)
        #expect(WatchBolus.step(volumes: volumes(1 ... 90, per: 3), maxBolus: 0.9) == 0, "Thirds don't fit hundredths")
    }

    @Test("Max bolus above the pump's largest bolus is cut to it") func pumpLimit() {
        let twentieths = volumes(1 ... 600, per: 20)
        #expect(WatchBolus.largestDose(volumes: twentieths, maxBolus: 35) == 30)
        #expect(WatchBolus.step(volumes: twentieths, maxBolus: 35) == Decimal(string: "0.05"))
        #expect(WatchBolus.largestDose(volumes: twentieths, maxBolus: 10) == 10)
        #expect(WatchBolus.largestDose(volumes: [], maxBolus: 10) == 10, "No pump: the setting is all there is")
        #expect(WatchBolus.largestDose(volumes: [.nan, .infinity], maxBolus: 10) == 10)
    }

    // MARK: Translating Beta's answers

    @Test("Every reason keeps its meaning") func reasons() {
        let expected: [(BolusOffer.Reason, WatchBolus.Reason)] = [
            (.off, .off), (.oldGlucose, .oldGlucose), (.noLoop, .noLoop), (.noData, .noData), (.pumpBusy, .pumpBusy),
            (.recentBolus, .recentBolus), (.maxIOB, .maxIOB), (.maxBolus, .maxBolus), (.unconfirmed, .unconfirmed),
            (.notReady, .noData), (.notNeeded, .noData)
        ]
        for (reason, answer) in expected { #expect(WatchBolus.Reason(reason) == answer) }
    }

    @Test("Only 'not needed' is a suggestion of 0") func suggestions() {
        #expect(WatchBolusSuggestion(.dose(4.2)) == .units(4.2))
        #expect(WatchBolusSuggestion(.none(.notNeeded)) == .units(0))
        #expect(WatchBolusSuggestion(.none(.notReady)) == .none(.noData))
        #expect(WatchBolusSuggestion(.none(.maxIOB)) == .none(.maxIOB))
    }

    @Test("The pump call's result says whether it is certain") func enactResults() {
        #expect(WatchBolusEnact(.started) == .accepted)
        #expect(WatchBolusEnact(.unknown) == .unknown)
        #expect(WatchBolusEnact(.tooLate) == .refused(.expired))
        #expect(WatchBolusEnact(.notGiven(reason: BolusOffer.Reason.recentBolus.text)) == .refused(.recentBolus))
        for reason in [BolusOffer.Reason.pumpBusy, .off, .noData, .unconfirmed] {
            #expect(WatchBolusEnact(.notGiven(reason: reason.text)) == .refused(.pumpBusy))
        }
        #expect(WatchBolusEnact(.init(enacted: false, message: BolusResult.refusalText)) == .refused(.pumpBusy))
        #expect(WatchBolusEnact(.init(enacted: false, message: "Error! comms lost")) == .unknown)
    }

    // MARK: Finding a dose in the pump's history

    private let offeredAt = Date(timeIntervalSince1970: 1_800_000_000)

    private var entry: WatchBolus.Entry {
        WatchBolus.Entry(
            id: "a1", grams: 45, offeredAt: offeredAt, centiunits: 420, doneCentiunits: 0, phase: .unknown, reason: nil
        )
    }

    private func bolus(
        after seconds: TimeInterval = 40,
        _ change: (inout WatchBolus.HistoryBolus) -> Void = { _ in }
    ) -> WatchBolus.HistoryBolus {
        var bolus = WatchBolus.HistoryBolus(
            date: offeredAt.addingTimeInterval(seconds), programmed: Decimal(4.2), amount: Decimal(4.2),
            isSMB: false, isExternal: false, isMutable: false
        )
        change(&bolus)
        return bolus
    }

    @Test("One finished bolus of the same size, at the right time, is this dose") func findsTheDose() {
        #expect(WatchBolus.given(for: entry, in: [bolus()]) == 420)
        #expect(WatchBolus.given(for: entry, in: [bolus { $0.amount = Decimal(2.15) }]) == 215)
        #expect(WatchBolus.given(for: entry, in: [bolus { $0.amount = Decimal(string: "2.175")! }]) == 217, "The least given")
        #expect(WatchBolus.given(for: entry, in: [bolus { $0.programmed = Decimal(4.200000000000001) }]) == 420)
        #expect(WatchBolus.given(for: entry, in: [bolus(after: -5)]) == 420)
        #expect(WatchBolus.given(for: entry, in: [bolus(after: 120)]) == 420)
    }

    @Test("Anything less certain says nothing") func historyIsNotSure() {
        let others: [WatchBolus.HistoryBolus] = [
            bolus(after: -6), bolus(after: 121), bolus { $0.isSMB = true }, bolus { $0.isExternal = true },
            bolus { $0.isMutable = true }, bolus { $0.programmed = 4.15 }, bolus { $0.programmed = Decimal(string: "4.204")! },
            bolus { $0.programmed = nil }
        ]
        #expect(WatchBolus.given(for: entry, in: []) == nil)
        #expect(WatchBolus.given(for: entry, in: [bolus { $0.amount = nil }]) == nil)
        for other in others { #expect(WatchBolus.given(for: entry, in: [other]) == nil, "\(other)") }
        #expect(WatchBolus.given(for: entry, in: others + [bolus()]) == 420)
        #expect(WatchBolus.given(for: entry, in: [bolus(), bolus(after: 60)]) == nil, "Two could be it")
    }

    @Test("Once the pump has answered, a later bolus can't be this dose") func windowEndsAtTheAnswer() {
        var answered = entry
        answered.answeredAt = offeredAt.addingTimeInterval(30)
        #expect(WatchBolus.given(for: answered, in: [bolus(after: 28)]) == 420)
        #expect(WatchBolus.given(for: answered, in: [bolus(after: 35)]) == 420)
        #expect(WatchBolus.given(for: answered, in: [bolus(after: 36)]) == nil)
        #expect(WatchBolus.given(for: answered, in: [bolus(after: 28), bolus(after: 60)]) == 420)
        // The pump can also take longer than 2 minutes to answer.
        answered.answeredAt = offeredAt.addingTimeInterval(300)
        #expect(WatchBolus.given(for: answered, in: [bolus(after: 200)]) == 420)
        // The clock was set back in between.
        answered.answeredAt = offeredAt.addingTimeInterval(-3600)
        #expect(WatchBolus.given(for: answered, in: [bolus(after: 28)]) == nil)
    }

    @Test("An unsure pump makes every dose offered before then unsure") func uncertainDelivery() {
        let uncertainty = WatchBolusUncertainty()
        #expect(!uncertainty.covers(entry))
        uncertainty.note(at: offeredAt.addingTimeInterval(-1))
        #expect(!uncertainty.covers(entry), "That was an earlier bolus")
        uncertainty.note(at: offeredAt.addingTimeInterval(400))
        #expect(uncertainty.covers(entry))
        #expect(uncertainty.covers(entry), "From then on")
    }

    // MARK: Waiting for callbacks

    @Test("The first answer counts, without waiting for the call to return") func firstAnswer() async {
        let (neverEnds, _) = AsyncStream.makeStream(of: Void.self)
        let answer = await WatchBolus.firstAnswer(ifNone: 0) { answer in
            answer(1)
            answer(2)
            for await _ in neverEnds {}
        }
        #expect(answer == 1)
    }

    @Test("A call that returns without answering gives the fallback") func noAnswer() async {
        #expect(await WatchBolus.firstAnswer(ifNone: 7) { _ in } == 7)
    }

    // MARK: Progress

    @Test("Progress is handled in order, repeats included, before the wait ends") func progressInOrder() async {
        let queue = WatchBolusProgressQueue()
        nonisolated(unsafe) var handled: [Decimal?] = []
        queue.start { fraction in
            // Slower for earlier values, which would mix up the order if they ran side by side.
            try? await Task.sleep(for: .milliseconds(handled.isEmpty ? 30 : 1))
            handled.append(fraction)
        }
        let sent: [Decimal?] = [nil, 0, 0.5, 0.5, 1, nil, nil]
        for fraction in sent { queue.add(fraction) }
        await queue.waitUntilHandled()
        #expect(handled == sent)
    }

    @Test("'Delivering' goes out every 2 seconds at most, endings always") func limitsProgressReplies() {
        var limit = WatchBolusReplyLimit()
        let delivering: [String: Any] = ["t": "result", "s": "delivering"]
        let ended: [String: Any] = ["t": "result", "s": "delivered"]
        let sends: [([String: Any], TimeInterval, Bool)] = [
            (delivering, 0, true), (delivering, 1.9, false), (ended, 1.9, true), (ended, 1.9, true),
            (delivering, 2, true), (delivering, 3, false),
            // The clock was set back.
            (delivering, -3600, true)
        ]
        for (reply, seconds, isSent) in sends {
            let allowed = limit.allows(reply, at: offeredAt.addingTimeInterval(seconds))
            #expect(allowed == isSent, "\(seconds) s")
        }
    }
}

#if canImport(CoreData)
    /// The parts that read Beta's real storage. These need Xcode.
    @Suite("Watch bolus: live wiring", .serialized) struct WatchBolusLiveTests {
        private let stack: CoreDataStack
        private let resolver: Resolver

        init() async throws {
            stack = try await CoreDataStack.createForTests()
            resolver = Assembler([
                StorageAssembly(),
                ServiceAssembly(),
                APSAssembly(),
                NetworkAssembly(),
                UIAssembly(),
                SecurityAssembly(),
                TestAssembly(testContext: stack.newTaskContext())
            ]).resolver
        }

        private func bolus(at date: Date, delivered: Double?, isSMB: Bool = false, isMutable: Bool = false) -> NewPumpEvent {
            NewPumpEvent(
                date: date,
                dose: DoseEntry(
                    type: .bolus,
                    startDate: date,
                    value: 2,
                    unit: .units,
                    deliveredUnits: delivered,
                    description: nil,
                    syncIdentifier: nil,
                    scheduledBasalRate: nil,
                    insulinType: .lyumjev,
                    automatic: isSMB,
                    manuallyEntered: false,
                    isMutable: isMutable
                ),
                raw: Data(),
                title: "Test bolus",
                type: .bolus
            )
        }

        @Test("A stored pump bolus is found with what it delivered") func readsPumpHistory() async throws {
            let offeredAt = Date().addingTimeInterval(-100)
            let entry = WatchBolus.Entry(
                id: "a1", grams: 0, offeredAt: offeredAt, centiunits: 200, doneCentiunits: 0, phase: .unknown, reason: nil
            )
            let storage = try #require(resolver.resolve(PumpHistoryStorage.self))
            try await storage.storePumpEvents([
                bolus(at: offeredAt.addingTimeInterval(-60), delivered: 2),
                bolus(at: offeredAt.addingTimeInterval(20), delivered: 1.5),
                bolus(at: offeredAt.addingTimeInterval(40), delivered: 2, isSMB: true),
                bolus(at: offeredAt.addingTimeInterval(60), delivered: nil, isMutable: true)
            ], replacePendingEvents: false)

            let found = try await WatchBolusActions.boluses(around: entry, in: stack)
            #expect(found.count == 3)
            #expect(WatchBolus.given(for: entry, in: found) == 150)
        }

        @Test("Stopping when the pump isn't bolusing answers no, though nothing is called back") func cancelAnswers() async {
            let actions = WatchBolusActions.live(
                resolver: resolver, waitForProgress: {}, uncertainty: WatchBolusUncertainty()
            )
            #expect(await actions.cancel() == false)
        }
    }
#endif
