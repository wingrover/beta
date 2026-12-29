import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Remembers every offer made to the watch and what became of it, so that one offer can never give two doses.
///
/// An offer is marked as used on disk before `claim` says yes. After that, no repeat, late message or restart
/// can use it again. Only the newest offer can be used, and only until Beta restarts.
/// Make only one ledger per file: the lock is what keeps claims apart.
final class WatchBolusLedger: @unchecked Sendable {
    private static let keepFor: TimeInterval = 24 * 60 * 60

    private let file: URL
    private let now: () -> Date
    private let lock = NSLock()

    /// `nil` until the file has been read. While it is `nil`, nothing is offered, claimed or written.
    private var loadedEntries: [WatchBolus.Entry]?

    init(file: URL, now: @escaping () -> Date) {
        self.file = file
        self.now = now
    }

    /// Makes a new offer and closes any older unused one, in one write. `nil` if that could not be written, and then
    /// nothing has changed: an older offer keeps what was left of its 60 seconds.
    func offer(grams: Int, centiunits: Int) -> WatchBolus.Entry? {
        lock.lock()
        defer { lock.unlock() }
        guard let entries = load() else { return nil }

        let date = now()
        let entry = WatchBolus.Entry(
            id: String(UUID().uuidString.prefix(8)),
            grams: grams,
            offeredAt: date,
            centiunits: centiunits,
            doneCentiunits: 0,
            phase: .offered,
            reason: nil
        )
        // A dose that isn't settled is kept whatever its age: the watch may still ask what happened to it.
        var updated = entries.filter { $0.phase.isUnsettled || date.timeIntervalSince($0.offeredAt) < Self.keepFor }
        for index in updated.indices { updated[index].closeIfUnused() }
        updated.append(entry)
        guard write(updated) else { return nil }
        loadedEntries = updated
        return entry
    }

    /// Uses up an offer. Only `.claimed` allows a dose, and an offer gets that answer at most once.
    /// `waited` is how many seconds the watch says it had the offer before it sent the dose.
    func claim(id: String, grams: Int, centiunits: Int, waited: Int?) -> WatchBolus.Claim {
        lock.lock()
        defer { lock.unlock() }
        guard var entries = load() else { return .unreadable }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return .notFound }
        guard entries[index].phase == .offered else { return .used }
        guard entries[index].grams == grams else { return .notFound }

        let age = now().timeIntervalSince(entries[index].offeredAt)
        guard age >= 0, age < TimeInterval(WatchBolus.offerLifetime), Self.cameInTime(offerAge: age, waited: waited) else {
            // Closed for good, so setting the clock back can't make it usable again.
            entries[index].closeIfUnused()
            loadedEntries = entries
            write(entries)
            return .expired
        }

        entries[index].phase = .working
        entries[index].centiunits = centiunits
        guard write(entries) else {
            // Nothing will be given. The offer is closed rather than left open: the user will be told "refused" and
            // may ask for a new one, and then a late copy of this message must not give a second dose. Making that
            // new offer rewrites the file, which closes this one on disk too.
            entries[index].phase = .refused
            entries[index].reason = .saveFailed
            loadedEntries = entries
            return .notSaved
        }
        loadedEntries = entries
        return .claimed(entries[index])
    }

    /// Whether the dose came without being held up for long. The offer's age by Beta's clock, less the time the watch says
    /// it had the offer, is how long the messages took. So the two clocks needn't agree.
    private static func cameInTime(offerAge: TimeInterval, waited: Int?) -> Bool {
        guard let waited, waited >= 0 else { return false }
        let heldUp = offerAge - TimeInterval(waited)
        return heldUp <= WatchBolus.longestHoldUp && heldUp >= -WatchBolus.waitTolerance
    }

    /// Records progress or an outcome. Ignored if it would undo what is already known; see `canMove`.
    /// Give `answeredAt` with the first record after the pump answered. It is kept from then on.
    func finish(
        id: String,
        phase: WatchBolus.Phase,
        done: Int,
        reason: WatchBolus.Reason?,
        answeredAt: Date? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard var entries = load(), let index = entries.firstIndex(where: { $0.id == id }) else { return }
        guard entries[index].phase.canMove(to: phase) else { return }

        entries[index].phase = phase
        entries[index].doneCentiunits = done
        entries[index].reason = reason
        if let answeredAt { entries[index].answeredAt = answeredAt }
        // Kept even if the write fails, because it is what happened. The file then still says "working",
        // which a restart reads as unknown.
        loadedEntries = entries
        write(entries)
    }

    func entry(_ id: String) -> WatchBolus.Entry? {
        lock.lock()
        defer { lock.unlock() }
        return load()?.first { $0.id == id }
    }

    // MARK: - The file. Call these only while holding the lock.

    /// Reads the file the first time it can. `nil` if it exists but can't be read, as on a phone that has restarted
    /// and not been unlocked yet: starting empty then would wipe the record of used offers.
    private func load() -> [WatchBolus.Entry]? {
        if let loadedEntries { return loadedEntries }

        var entries: [WatchBolus.Entry]
        do {
            let data = try Data(contentsOf: file)
            // A damaged file starts empty. That is safe: an offer that isn't listed can't be claimed.
            entries = (try? JSONDecoder().decode([WatchBolus.Entry].self, from: data)) ?? []
        } catch CocoaError.fileReadNoSuchFile {
            entries = []
        } catch {
            return nil
        }

        // Nothing is under way when the app has just started, so any work was cut off part way through. Unused offers
        // end here too, as "nothing was given". That is certain, because `claim` never says yes until "working" has
        // reached storage: a file that still says "offered" means no dose was allowed, even after a power cut.
        // This needs no write, because every start does it again.
        for index in entries.indices {
            if entries[index].phase.isLive { entries[index].phase = .unknown }
            entries[index].closeIfUnused()
        }
        loadedEntries = entries
        return entries
    }

    /// Replaces the whole file in one step, so it is never left half written, and waits until it would survive a power
    /// cut. `false` if any of that failed; the file may then hold either the old or the new entries.
    @discardableResult private func write(_ entries: [WatchBolus.Entry]) -> Bool {
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
            // Lets the file be read and written while the phone is locked in a pocket.
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        do {
            try JSONEncoder().encode(entries).write(to: file, options: options)
        } catch {
            return false
        }
        // The folder too, because it records which file now has this name.
        return Self.flushToStorage(file) && Self.flushToStorage(file.deletingLastPathComponent())
    }

    /// Forces a file or folder out of memory and onto storage.
    private static func flushToStorage(_ url: URL) -> Bool {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        #if canImport(Darwin)
            // On Apple systems fsync can leave the data in the drive's own cache, which a power cut loses.
            // No falling back to fsync: if this fails, the dose is refused.
            return fcntl(descriptor, F_FULLFSYNC) != -1
        #else
            return fsync(descriptor) == 0
        #endif
    }
}

private extension WatchBolus.Entry {
    /// Ends an offer that was never used. "Refused, expired" tells the watch nothing was given and to ask again.
    mutating func closeIfUnused() {
        guard phase == .offered else { return }
        phase = .refused
        reason = .expired
    }
}

private extension WatchBolus.Phase {
    var isLive: Bool { self == .working || self == .delivering }
    var isUnsettled: Bool { isLive || self == .unknown }

    /// Only `claim` can start work, and a certain outcome is final. "Unknown" can still become certain.
    func canMove(to next: WatchBolus.Phase) -> Bool {
        switch self {
        case .offered,
             .unknown: return next != .offered && !next.isLive
        case .working: return next != .offered
        case .delivering:
            // The pump has started, so "refused" or "carbs only" can no longer be true.
            return [.delivering, .delivered, .stopped, .endedEarly, .unknown].contains(next)
        case .carbsNotBolus,
             .carbsOnly,
             .delivered,
             .endedEarly,
             .refused,
             .stopped: return false
        }
    }
}
