import Foundation
import Testing

@testable import Trio

@Suite("Watch bolus: messages") struct WatchBolusMessageTests {
    /// Builds the message the way the Garmin link delivers it.
    private func request(_ message: [String: Any]) -> WatchBolus.Request? {
        WatchBolus.Request(NSDictionary(dictionary: message))
    }

    private func give(id: Any = "a1", grams: Any = 45, centiunits: Any = 420) -> WatchBolus.Request? {
        request(["t": "give", "id": id, "g": grams, "cu": centiunits])
    }

    @Test("Each message in the table is understood") func parsesEveryRequest() {
        #expect(request(["t": "status"]) == .status(n: nil))
        #expect(request(["t": "offer", "g": 45]) == .offer(grams: 45))
        #expect(give() == .give(id: "a1", grams: 45, centiunits: 420))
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
        let expected = WatchBolus.Request.give(id: "a1", grams: 45, centiunits: 420)
        #expect(give(grams: NSNumber(value: 45), centiunits: NSNumber(value: 420)) == expected)
        #expect(give(grams: NSNumber(value: 45.0), centiunits: NSNumber(value: 420.0)) == expected)
        #expect(give(grams: NSNumber(value: 0), centiunits: NSNumber(value: 1)) == .give(id: "a1", grams: 0, centiunits: 1))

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
        #expect(request(["t": "give", "id": "a1", "g": 45]) == nil)
        #expect(request(["t": "give", "id": "a1", "cu": 420]) == nil)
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
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 400) == .claimed(expected), "The confirmed dose is recorded")
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 400) == .used)
        #expect(ledger.entry(offer.id) == expected)
    }

    @Test("An offer lasts 60 seconds by Beta's clock") func claimExpires() throws {
        let ledger = openLedger()
        let start = now
        func claim(after seconds: TimeInterval) throws -> WatchBolus.Claim {
            now = start
            let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
            now = start.addingTimeInterval(seconds)
            return ledger.claim(id: offer.id, grams: 45, centiunits: 420)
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
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .expired)
        now -= 30
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .used)
        #expect(openLedger().claim(id: offer.id, grams: 45, centiunits: 420) == .used)
        #expect(ledger.entry(offer.id)?.phase == .refused)
        #expect(ledger.entry(offer.id)?.reason == .expired)
    }

    @Test("Grams must match the offer") func gramsMustMatchTheOffer() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(ledger.claim(id: offer.id, grams: 60, centiunits: 420) == .notFound)
        #expect(ledger.entry(offer.id) == offer)
        #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420)))
    }

    @Test("An unknown id is not found, and other offers are untouched") func unknownIDIsNotFound() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(ledger.claim(id: "nope", grams: 45, centiunits: 420) == .notFound)
        #expect(ledger.entry("nope") == nil)
        #expect(ledger.entry(offer.id) == offer)
    }

    @Test("A used offer stays used at any age, with any grams, after a restart") func usedStaysUsed() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420)))
        ledger.finish(id: offer.id, phase: .delivered, done: 420, reason: nil)
        for seconds: TimeInterval in [0, 60, 3600, -7200] {
            now += seconds
            #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .used)
            #expect(ledger.claim(id: offer.id, grams: 60, centiunits: 420) == .used)
            #expect(openLedger().claim(id: offer.id, grams: 45, centiunits: 420) == .used)
        }
    }

    @Test("Twenty claims at the same moment give one dose") func twentyClaimsAtOnce() throws {
        let ledger = openLedger()
        for _ in 0 ..< 20 {
            let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
            let lock = NSLock()
            nonisolated(unsafe) var claims: [WatchBolus.Claim] = []
            DispatchQueue.concurrentPerform(iterations: 20) { _ in
                let claim = ledger.claim(id: offer.id, grams: 45, centiunits: 420)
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
        #expect(isClaimed(ledger.claim(id: working.id, grams: 45, centiunits: 420)))
        let delivering = try #require(ledger.offer(grams: 30, centiunits: 300))
        #expect(isClaimed(ledger.claim(id: delivering.id, grams: 30, centiunits: 300)))
        let delivered = try #require(ledger.offer(grams: 20, centiunits: 200))
        #expect(isClaimed(ledger.claim(id: delivered.id, grams: 20, centiunits: 200)))
        ledger.finish(id: delivering.id, phase: .delivering, done: 100, reason: nil)
        ledger.finish(id: delivered.id, phase: .delivered, done: 200, reason: nil)

        let restarted = openLedger()
        #expect(restarted.entry(working.id)?.phase == .unknown)
        #expect(restarted.entry(delivering.id)?.phase == .unknown)
        #expect(restarted.entry(delivering.id)?.doneCentiunits == 100)
        #expect(restarted.entry(delivered.id)?.phase == .delivered)
        #expect(restarted.claim(id: working.id, grams: 45, centiunits: 420) == .used)
        #expect(restarted.claim(id: delivering.id, grams: 30, centiunits: 300) == .used)
    }

    @Test("If the file can't be written, nothing is offered or claimed") func unwritableFileRefuses() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        try makeUnwritable()
        #expect(ledger.offer(grams: 30, centiunits: 300) == nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .notSaved)
    }

    @Test("An offer whose claim wasn't saved can't be used later") func unsavedClaimIsDead() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        try makeUnwritable()
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .notSaved)
        #expect(ledger.entry(offer.id)?.phase == .refused)
        #expect(ledger.entry(offer.id)?.reason == .saveFailed)

        // Writing works again. The user was told "refused" and asks for a new offer; the old message then turns up late.
        try makeFolder()
        #expect(ledger.offer(grams: 45, centiunits: 420) != nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .used)
        #expect(openLedger().claim(id: offer.id, grams: 45, centiunits: 420) == .used)
    }

    @Test("A damaged file starts empty") func corruptFileStartsEmpty() throws {
        let first = openLedger()
        let used = try #require(first.offer(grams: 45, centiunits: 420))
        #expect(isClaimed(first.claim(id: used.id, grams: 45, centiunits: 420)))
        let unused = try #require(first.offer(grams: 45, centiunits: 420))
        try Data("not json".utf8).write(to: file)

        let ledger = openLedger()
        for id in [used.id, unused.id] {
            #expect(ledger.entry(id) == nil)
            #expect(ledger.claim(id: id, grams: 45, centiunits: 420) == .notFound)
        }
        #expect(ledger.offer(grams: 45, centiunits: 420) != nil, "It works again from here")
    }

    /// Stands in for a phone that restarted and hasn't been unlocked: the file is there but can't be read.
    @Test("A file that can't be read yet is left alone, and read once it can be") func unreadableFileIsKept() throws {
        let first = openLedger()
        let offer = try #require(first.offer(grams: 45, centiunits: 420))
        #expect(isClaimed(first.claim(id: offer.id, grams: 45, centiunits: 420)))

        let aside = folder.appendingPathComponent("aside.json")
        try FileManager.default.moveItem(at: file, to: aside)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        let ledger = openLedger()
        #expect(ledger.offer(grams: 30, centiunits: 300) == nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .notSaved)
        #expect(ledger.entry(offer.id) == nil)
        ledger.finish(id: offer.id, phase: .delivered, done: 420, reason: nil)

        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: aside, to: file)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .used)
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

        #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420)))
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
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .used)
        #expect(openLedger().claim(id: offer.id, grams: 45, centiunits: 420) == .used)
    }

    @Test("The true outcome shows even if it can't be written") func unsavedFinishStillShows() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420)))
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
        #expect(ledger.claim(id: offer.id, grams: offer.grams, centiunits: offer.centiunits) == .used)
    }

    @Test("A new offer closes the older unused one") func newOfferClosesOlder() throws {
        let ledger = openLedger()
        let used = try #require(ledger.offer(grams: 20, centiunits: 200))
        #expect(isClaimed(ledger.claim(id: used.id, grams: 20, centiunits: 200)))
        let older = try #require(ledger.offer(grams: 45, centiunits: 420))
        let newer = try #require(ledger.offer(grams: 30, centiunits: 300))

        let onDisk = try JSONDecoder().decode([WatchBolus.Entry].self, from: Data(contentsOf: file))
        #expect(onDisk.first { $0.id == older.id }?.phase == .refused, "Closed in the same write as the new offer")

        expectClosed(older, in: ledger)
        #expect(ledger.entry(used.id)?.phase == .working, "A dose under way is untouched")
        #expect(isClaimed(ledger.claim(id: newer.id, grams: 30, centiunits: 300)))
    }

    @Test("A new offer that can't be written leaves the older one as it was") func failedOfferChangesNothing() throws {
        let ledger = openLedger()
        let older = try #require(ledger.offer(grams: 45, centiunits: 420))
        try makeUnwritable()
        #expect(ledger.offer(grams: 30, centiunits: 300) == nil)
        #expect(ledger.entry(older.id) == older)

        try makeFolder()
        now += 60
        #expect(ledger.claim(id: older.id, grams: 45, centiunits: 420) == .expired, "Its 60 seconds did not start again")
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
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .notSaved)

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

        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .notSaved)
        #expect(ledger.offer(grams: 30, centiunits: 300) == nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .used)
    }

    @Test("A dose that isn't settled is never dropped for its age") func keepsUnsettledDoses() throws {
        let ledger = openLedger()
        func claimed(then phase: WatchBolus.Phase?) throws -> WatchBolus.Entry {
            let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
            #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420)))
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
            #expect(isClaimed(ledger.claim(id: offer.id, grams: 45, centiunits: 420)))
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

    @Test("Entries are kept for 24 hours") func keepsADay() throws {
        let ledger = openLedger()
        let offer = try #require(ledger.offer(grams: 45, centiunits: 420))
        now += 24 * 3600 - 1
        #expect(ledger.offer(grams: 30, centiunits: 300) != nil)
        #expect(openLedger().entry(offer.id) != nil)
        now += 1
        #expect(ledger.offer(grams: 30, centiunits: 300) != nil)
        #expect(openLedger().entry(offer.id) == nil)
        #expect(ledger.claim(id: offer.id, grams: 45, centiunits: 420) == .notFound)
    }
}
