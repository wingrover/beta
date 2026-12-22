import Foundation

/// Remembers every offer made to the watch and what became of it, so that one offer can never give two doses.
///
/// An offer is marked as used on disk before `claim` says yes. After that, no repeat, late message or restart
/// can use it again. Make only one ledger per file: the lock is what keeps claims apart.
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

    /// Makes a new offer. `nil` if it could not be written.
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
        let updated = entries.filter { date.timeIntervalSince($0.offeredAt) < Self.keepFor } + [entry]
        guard write(updated) else { return nil }
        loadedEntries = updated
        return entry
    }

    /// Uses up an offer. Only `.claimed` allows a dose, and an offer gets that answer at most once.
    func claim(id: String, grams: Int, centiunits: Int) -> WatchBolus.Claim {
        lock.lock()
        defer { lock.unlock() }
        guard var entries = load() else { return .notSaved }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return .notFound }
        guard entries[index].phase == .offered else { return .used }
        guard entries[index].grams == grams else { return .notFound }

        let age = now().timeIntervalSince(entries[index].offeredAt)
        guard age >= 0, age < TimeInterval(WatchBolus.offerLifetime) else {
            // Closed for good, so setting the clock back can't make it usable again.
            entries[index].phase = .refused
            entries[index].reason = .expired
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

    /// Records progress or an outcome. Ignored if it would undo what is already known; see `canMove`.
    func finish(id: String, phase: WatchBolus.Phase, done: Int, reason: WatchBolus.Reason?) {
        lock.lock()
        defer { lock.unlock() }
        guard var entries = load(), let index = entries.firstIndex(where: { $0.id == id }) else { return }
        guard entries[index].phase.canMove(to: phase) else { return }

        entries[index].phase = phase
        entries[index].doneCentiunits = done
        entries[index].reason = reason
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

        // Nothing is under way when the app has just started, so any work was cut off part way through.
        for index in entries.indices where entries[index].phase.isLive {
            entries[index].phase = .unknown
        }
        loadedEntries = entries
        return entries
    }

    /// Replaces the whole file in one step, so it is never left half written.
    @discardableResult private func write(_ entries: [WatchBolus.Entry]) -> Bool {
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
            // Lets the file be read and written while the phone is locked in a pocket.
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        do {
            try JSONEncoder().encode(entries).write(to: file, options: options)
            return true
        } catch {
            return false
        }
    }
}

private extension WatchBolus.Phase {
    var isLive: Bool { self == .working || self == .delivering }

    /// Only `claim` can start work, and a certain outcome is final. "Unknown" can still become certain.
    func canMove(to next: WatchBolus.Phase) -> Bool {
        switch self {
        case .offered,
             .unknown: return next != .offered && !next.isLive
        case .delivering,
             .working: return next != .offered
        case .carbsNotBolus,
             .carbsOnly,
             .delivered,
             .endedEarly,
             .refused,
             .stopped: return false
        }
    }
}
