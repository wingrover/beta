#if canImport(CoreData)
    import CoreData
    import Swinject
#endif
import Foundation
import Testing

@testable import Trio

@Suite("Carb widget: glucose") struct CarbWidgetGlucoseTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ glucose: Int, previous: Int? = nil, age: TimeInterval = 0, gap: TimeInterval = 300) -> CarbWidget.Reading {
        let date = now.addingTimeInterval(-age)
        return CarbWidget.Reading(
            glucose: glucose, date: date, trend: "→",
            previous: previous.map { (glucose: $0, date: date.addingTimeInterval(-gap)) }
        )
    }

    @Test("A reading is stale only once it is over 10 minutes old") func staleness() {
        #expect(!reading(100, age: 0).isStale(at: now))
        #expect(!reading(100, age: 600).isStale(at: now))
        #expect(reading(100, age: 601).isStale(at: now))
        #expect(reading(100, age: -61).isStale(at: now), "A future date cannot be trusted")
    }

    @Test("Glucose is shown in the user's units") func glucoseUnits() {
        let separator = Locale.current.decimalSeparator ?? "."
        #expect(CarbWidget.glucoseText(140, units: "mg/dL") == "140")
        #expect(CarbWidget.glucoseText(140, units: "mmol/L") == "7\(separator)8")
        #expect(CarbWidget.glucoseText(180, units: "mmol/L") == "10\(separator)0")
    }

    @Test("Delta is signed and matches the two values shown") func deltaUnits() {
        let separator = Locale.current.decimalSeparator ?? "."
        #expect(CarbWidget.deltaText(reading(140, previous: 131), units: "mg/dL") == "+9")
        #expect(CarbWidget.deltaText(reading(140, previous: 131), units: "mmol/L") == "+0\(separator)5")
        let falling = CarbWidget.deltaText(reading(131, previous: 140), units: "mmol/L")
        #expect(falling?.hasSuffix("0\(separator)5") == true && falling?.hasPrefix("+") == false)
    }

    @Test("No delta without a recent previous reading") func deltaGap() {
        #expect(CarbWidget.deltaText(reading(140), units: "mg/dL") == nil)
        #expect(CarbWidget.deltaText(reading(140, previous: 131, gap: 901), units: "mg/dL") == nil)
        #expect(CarbWidget.deltaText(reading(140, previous: 131, gap: 900), units: "mg/dL") == "+9")
    }

    @Test("The timeline redraws when the reading goes stale and when the selection expires") func timeline() {
        var state = CarbWidget.State()
        state.select(30, offer: nil, maxCarbs: 250, now: now)
        let snapshot = CarbWidget.Snapshot(
            reading: reading(100), units: "mg/dL", high: 180, low: 70, target: 100, colorScheme: "staticColor", maxCarbs: 250
        )
        let dates = CarbWidget.changeDates(snapshot: snapshot, state: state, after: now)
        #expect(dates == dates.sorted())
        #expect(dates.first == now.addingTimeInterval(30))
        #expect(state.liveSelection(at: now.addingTimeInterval(30)) == nil)
        let firstStale = dates.first { snapshot.reading!.isStale(at: $0) }
        #expect(firstStale == now.addingTimeInterval(601))
    }
}

@Suite("Carb widget: choosing an amount") struct CarbWidgetSelectionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A selection lasts 30 seconds, then logs nothing") func expiry() throws {
        var state = CarbWidget.State()
        state.select(30, offer: nil, maxCarbs: 250, now: now)
        let id = try #require(state.selection?.id)

        var inTime = state
        guard case let .claimed(selection) = inTime.claim(id: id, withBolus: false, now: now.addingTimeInterval(29.9)) else {
            Issue.record("Should be claimed just before it expires")
            return
        }
        #expect(selection.grams == 30)

        var late = state
        #expect(late.claim(id: id, withBolus: false, now: now.addingTimeInterval(30)) == .expired)
        #expect(late.claim(id: id, withBolus: false, now: now.addingTimeInterval(31)) == .expired)

        var clockMovedBack = state
        #expect(clockMovedBack.claim(id: id, withBolus: false, now: now.addingTimeInterval(-5)) == .expired)
    }

    @Test("A Log button only logs the amount it shows") func superseded() throws {
        var state = CarbWidget.State()
        state.select(30, offer: nil, maxCarbs: 250, now: now)
        let shown = try #require(state.selection?.id)
        state.select(45, offer: nil, maxCarbs: 250, now: now)
        #expect(state.selection?.grams == 45)
        #expect(state.claim(id: shown, withBolus: false, now: now) == .superseded)
        #expect(state.selection == nil)
    }

    @Test("Choosing another amount restarts the 30 seconds") func chooseAgain() {
        var state = CarbWidget.State()
        state.select(15, offer: nil, maxCarbs: 250, now: now)
        state.select(30, offer: nil, maxCarbs: 250, now: now.addingTimeInterval(29))
        #expect(state.liveSelection(at: now.addingTimeInterval(58))?.grams == 30)
        #expect(state.liveSelection(at: now.addingTimeInterval(59)) == nil)
    }

    @Test("Amounts over max carbs cannot be chosen") func maxCarbsWhenChoosing() {
        var state = CarbWidget.State()
        state.select(45, offer: nil, maxCarbs: 40, now: now)
        #expect(state.selection == nil)
        state.select(30, offer: nil, maxCarbs: 40, now: now)
        #expect(state.selection?.grams == 30)
        state.select(45, offer: nil, maxCarbs: 40, now: now)
        #expect(state.selection?.grams == 30)
        state.select(45, offer: nil, maxCarbs: 45, now: now)
        #expect(state.selection?.grams == 45)
    }

    @Test("Nothing can be chosen while a save is running; an overdue save is not shown as logged") func whileSaving() throws {
        var state = CarbWidget.State()
        state.select(30, offer: nil, maxCarbs: 250, now: now)
        _ = state.claim(id: try #require(state.selection?.id), withBolus: false, now: now)
        state.select(45, offer: nil, maxCarbs: 250, now: now.addingTimeInterval(1))
        #expect(state.selection == nil)
        #expect(state.isSaving(at: now.addingTimeInterval(29)))
        #expect(!state.isSaving(at: now.addingTimeInterval(30)))
        #expect(state.saving != nil && state.outcome == nil)
    }
}

@Suite("Carb widget: logging") struct CarbWidgetLoggerTests {
    private actor Saves {
        private(set) var entries: [(grams: Int, date: Date)] = []
        func add(_ grams: Int, _ date: Date) { entries.append((grams, date)) }
    }

    private struct SaveError: Error {}

    private let store = CarbWidget.Store(defaults: UserDefaults(suiteName: "CarbWidgetTests.\(UUID().uuidString)")!)
    private let saves = Saves()

    private func logger(
        maxCarbs: Decimal = 250,
        ready: @escaping () async throws -> Void = {},
        saveError: Error? = nil
    ) -> CarbWidgetLogger {
        CarbWidgetLogger(
            store: store,
            waitUntilReady: ready,
            maxCarbs: { maxCarbs },
            dose: { _ in
                Issue.record("Carbs only must never ask for a dose")
                return .none(.off)
            },
            save: { [saves] grams, date in
                try await Task.sleep(for: .milliseconds(20))
                if let saveError { throw saveError }
                await saves.add(grams, date)
            },
            bolus: { _, _, _ in Issue.record("Carbs only must never bolus") }
        )
    }

    private func choose(_ grams: Int, at date: Date = Date()) throws -> String {
        store.choose { $0.select(grams, offer: nil, maxCarbs: nil, now: date) }
        return try #require(store.state.selection?.id)
    }

    private var failure: String? {
        if case let .failed(message, _) = store.state.outcome { return message }
        return nil
    }

    @Test("One tap logs the amount at the time of the tap") func logsOnce() async throws {
        let id = try choose(30)
        let tappedAt = Date()
        await logger().log(selectionID: id, withBolus: false, tappedAt: tappedAt)
        let entries = await saves.entries
        #expect(entries.count == 1)
        #expect(entries.first?.grams == 30)
        #expect(entries.first?.date == tappedAt)
        #expect(store.state.outcome == .logged(grams: 30, at: tappedAt))
        #expect(store.state.saving == nil && store.state.selection == nil)
    }

    @Test("Many simultaneous taps log once and still report success") func doubleTap() async throws {
        let id = try choose(45)
        let tappedAt = Date()
        let logger = logger()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 20 { group.addTask { await logger.log(selectionID: id, withBolus: false, tappedAt: tappedAt) } }
        }
        await logger.log(selectionID: id, withBolus: false, tappedAt: Date())
        #expect(await saves.entries.count == 1)
        #expect(store.state.outcome == .logged(grams: 45, at: tappedAt))
    }

    @Test("An expired tap logs nothing and says so") func expired() async throws {
        let id = try choose(30, at: Date().addingTimeInterval(-30))
        await logger().log(selectionID: id, withBolus: false, tappedAt: Date())
        #expect(await saves.entries.isEmpty)
        #expect(failure != nil)
    }

    @Test("A slow cold launch does not count against the 30 seconds") func slowLaunch() async throws {
        let tappedAt = Date()
        let id = try choose(30, at: tappedAt.addingTimeInterval(-29.8))
        await logger(ready: { try await Task.sleep(for: .milliseconds(400)) })
            .log(selectionID: id, withBolus: false, tappedAt: tappedAt)
        #expect(await saves.entries.count == 1)
    }

    @Test("Over max carbs is refused at the live limit, not trimmed") func maxCarbs() async throws {
        let id = try choose(60)
        await logger(maxCarbs: 50).log(selectionID: id, withBolus: false, tappedAt: Date())
        #expect(await saves.entries.isEmpty)
        #expect(failure?.contains("50") == true)
    }

    @Test("Exactly max carbs is allowed") func exactlyMaxCarbs() async throws {
        let id = try choose(60)
        await logger(maxCarbs: 60).log(selectionID: id, withBolus: false, tappedAt: Date())
        #expect(await saves.entries.count == 1)
    }

    @Test("An app that wakes up too late saves nothing") func lateStart() async throws {
        let tappedAt = Date()
        let id = try choose(30, at: tappedAt)
        var late = logger()
        late.currentDate = { tappedAt.addingTimeInterval(CarbWidget.saveStartLimit) }
        await late.log(selectionID: id, withBolus: false, tappedAt: tappedAt)
        #expect(await saves.entries.isEmpty)
        #expect(failure != nil)
    }

    @Test("A save that starts too late saves nothing, says so, and leaves a newer choice alone") func replacedClaim() async throws {
        let old = Date().addingTimeInterval(-60)
        let id = try choose(30, at: old)
        await logger(ready: { [store] in
            store.choose { $0.select(45, offer: nil, maxCarbs: nil, now: Date()) }
        }).log(selectionID: id, withBolus: false, tappedAt: old)
        #expect(await saves.entries.isEmpty)
        #expect(store.state.selection?.grams == 45)
        #expect(failure?.contains("30") == true)
    }

    @Test("Choosing at the same moment as a log cannot undo it or log twice") func chooseDuringClaim() async throws {
        let id = try choose(30)
        let now = Date()
        // The extension reads the state, the app claims, then the extension writes its choice.
        store.choose { state in
            _ = store.update { $0.claim(id: id, withBolus: false, now: now) }
            state.select(45, offer: nil, maxCarbs: nil, now: now)
        }
        #expect(store.state.saving?.id == id)
        #expect(store.state.liveSelection(at: now) == nil)
        let newID = try #require(store.state.selection?.id)
        await logger().log(selectionID: id, withBolus: false, tappedAt: now)
        await logger().log(selectionID: newID, withBolus: false, tappedAt: now)
        #expect(await saves.entries.isEmpty)
        #expect(store.state.saving?.id == id)
    }

    @Test("A used choice cannot be logged again, and a mismatched tap uses up the choice") func closedChoices() async throws {
        let id = try choose(30)
        await logger().log(selectionID: "older button", withBolus: false, tappedAt: Date())
        #expect(store.state.selection == nil)
        #expect(failure != nil)
        await logger().log(selectionID: id, withBolus: false, tappedAt: Date())
        #expect(await saves.entries.isEmpty)
    }

    @Test("A new choice clears the last result, but not a save that never reported back") func newChoice() async throws {
        await logger().log(selectionID: try choose(30), withBolus: false, tappedAt: Date())
        _ = try choose(15)
        #expect(store.state.outcome == nil)

        let old = Date().addingTimeInterval(-60)
        let lost = try choose(45, at: old)
        _ = store.update { $0.claim(id: lost, withBolus: false, now: old) }
        _ = try choose(15)
        #expect(store.state.saving?.id == lost)
        #expect(store.state.liveSelection(at: Date())?.grams == 15)
    }

    @Test("A stray tap does not hide a save in progress") func strayTapWhileSaving() async throws {
        let id = try choose(30)
        _ = store.update { $0.claim(id: id, withBolus: false, now: Date()) }
        await logger().log(selectionID: "stray", withBolus: false, tappedAt: Date())
        #expect(store.state.saving?.id == id)
        #expect(store.state.outcome == nil)
        #expect(await saves.entries.isEmpty)
    }

    @Test("A failed start or save is reported, never shown as logged") func failures() async throws {
        await logger(ready: { throw SaveError() }).log(selectionID: try choose(30), withBolus: false, tappedAt: Date())
        #expect(await saves.entries.isEmpty)
        #expect(failure != nil)

        await logger(saveError: SaveError()).log(selectionID: try choose(15), withBolus: false, tappedAt: Date())
        #expect(await saves.entries.isEmpty)
        #expect(failure?.contains("15") == true)
        #expect(store.state.saving == nil)
    }
}

@Suite("Carb widget: app start and storage", .serialized) struct CarbWidgetAppTests {
    @Test("Waiting for the app ends when it is ready, has failed, or takes too long") @MainActor func readiness() async throws {
        await #expect(throws: AppReadiness.NotReadyError.self) {
            try await AppReadiness.waitUntilReady(timeout: 0.2, state: { .starting })
        }
        await #expect(throws: AppReadiness.NotReadyError.self) {
            try await AppReadiness.waitUntilReady(state: { .failed })
        }
        var checks = 0
        try await AppReadiness.waitUntilReady(timeout: 5, state: {
            checks += 1
            return checks < 4 ? .starting : .ready
        })
        #expect(checks >= 4)
    }

    // Core Data and app groups exist only on Apple systems, so LinuxTests skips these two.
    #if canImport(CoreData)
        private final class UnsavableContext: NSManagedObjectContext {
            override func save() throws { throw CocoaError(.persistentStoreSave) }
        }

        @Test("storeCarbs throws when Core Data refuses the save") func storeCarbsReportsFailure() async throws {
            let stack = try await CoreDataStack.createForTests()
            let context = UnsavableContext(concurrencyType: .privateQueueConcurrencyType)
            context.persistentStoreCoordinator = stack.persistentContainer.persistentStoreCoordinator
            let resolver = Assembler([
                StorageAssembly(), ServiceAssembly(), APSAssembly(), NetworkAssembly(), UIAssembly(), SecurityAssembly(),
                TestAssembly(testContext: context)
            ]).resolver
            let storage = try #require(resolver.resolve(CarbsStorage.self))
            await #expect(throws: (any Error).self) {
                try await storage.storeCarbs([storage.makeCarbEntry(carbs: 30, date: Date())], areFetchedFromRemote: false)
            }
        }

        @Test("The app has the app group the widget reads from") func appGroup() {
            #expect(CarbWidget.Store.shared != nil)
        }
    #endif
}
