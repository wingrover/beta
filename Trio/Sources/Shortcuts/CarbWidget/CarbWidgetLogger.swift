import Foundation
import WidgetKit

/// Turns one tap on the widget's "Log" into at most one carb entry and one bolus, and always records what happened.
struct CarbWidgetLogger {
    let store: CarbWidget.Store
    let waitUntilReady: () async throws -> Void
    let maxCarbs: () async -> Decimal
    /// The bolus for these carbs right now, with every safety check applied.
    let dose: (_ grams: Int) async -> BolusOffer
    let save: (_ grams: Int, _ date: Date) async throws -> Void
    /// Asks the pump for a bolus, once. Reports as soon as the pump answers, which can be long before it returns.
    /// `mayStart` must be called immediately before the pump command, with nothing awaited in between.
    let bolus: (_ units: Decimal, _ mayStart: () -> Bool, _ report: @escaping (BolusResult) -> Void) async -> Void
    var reloadWidget: () -> Void = {}
    var currentDate: () -> Date = { Date() }

    func log(selectionID: String, withBolus: Bool, tappedAt: Date) async {
        // Claimed before the first await, so a double tap finds nothing left to use.
        let claim = store.update { $0.claim(id: selectionID, withBolus: withBolus, now: tappedAt) }
        reloadWidget()

        let selection: CarbWidget.Selection
        let nothing = withBolus ? String(localized: "Nothing logged or given") : String(localized: "Not logged")
        switch claim {
        case let .claimed(claimed): selection = claimed
        case .alreadyClaimed: return
        case .expired: return reject(String(localized: "\(nothing): the choice expired. Choose again."))
        case .superseded: return reject(String(localized: "\(nothing): the amount changed. Choose again."))
        }

        let grams = selection.grams
        let notLogged = withBolus
            ? String(localized: "\(grams) g not logged, no bolus given")
            : String(localized: "\(grams) g not logged")
        do {
            try await waitUntilReady()
        } catch {
            return fail(selection, String(localized: "\(notLogged): Beta could not start. Open Beta."))
        }

        let limit = await maxCarbs()
        guard CarbWidget.isAllowed(grams, maxCarbs: limit) else {
            return fail(selection, String(localized: "\(notLogged): max carbs is \(limit.formatted()) g."))
        }

        let fresh = withBolus ? await dose(grams) : nil

        // iOS can suspend the app during a slow start and resume it much later. Too late means no entry. Nothing is
        // awaited between here and the save, so this also stops an old dose being offered again as a fresh one.
        guard store.state.maySave(id: selection.id, now: currentDate()) else {
            return fail(selection, String(localized: "\(notLogged): Beta took too long to start. Try again."))
        }

        var units: Decimal?
        switch fresh {
        case nil: break
        case let .some(.none(reason)):
            return fail(selection, "\(notLogged): \(reason.text)")
        case let .some(.dose(amount)):
            // Only the dose on the button was confirmed. A different one has to be seen first.
            guard selection.offer == .dose(amount) else {
                store.update { $0.offerAgain(selection, offer: .dose(amount), now: currentDate()) }
                return reloadWidget()
            }
            units = amount
        }

        do {
            try await save(grams, tappedAt)
        } catch {
            debug(.service, "\(DebuggingIdentifiers.failed) Carb widget could not save \(grams) g: \(error)")
            return fail(selection, String(localized: "\(notLogged): saving failed. Open Beta."))
        }
        guard let units else { return finish(selection, .logged(grams: grams, at: tappedAt)) }

        // Checked again, because the app can be suspended during the save too. A late bolus is never given.
        // The same check is handed on, to be made again at the last moment before the pump command.
        let mayStart = { store.state.maySave(id: selection.id, now: currentDate()) }
        let report = { (result: BolusResult) in
            switch result {
            case .started: finish(selection, .bolused(grams: grams, units: units, at: currentDate()))
            case let .notGiven(reason): finish(selection, .bolusNotGiven(grams: grams, reason: reason, at: currentDate()))
            case .unknown: finish(selection, .bolusUnknown(grams: grams, units: units, at: currentDate()))
            }
        }
        guard mayStart() else { return report(.tooLate) }
        // The pump can take longer to answer than a save may run, so opening Beta must not settle this meanwhile.
        store.bolusStarted(id: selection.id)
        defer { store.bolusReturned(id: selection.id) }
        await bolus(units, mayStart, report)
        // Ignored if a result was reported. Without one, the pump may or may not have the command.
        finish(selection, .bolusUnknown(grams: grams, units: units, at: currentDate()))
    }

    private func finish(_ selection: CarbWidget.Selection, _ outcome: CarbWidget.Outcome) {
        if store.update({ $0.finish(id: selection.id, outcome) }) { reloadWidget() }
    }

    private func fail(_ selection: CarbWidget.Selection, _ message: String) {
        finish(selection, .failed(message: message, at: currentDate()))
    }

    private func reject(_ message: String) {
        store.update { $0.reject(.failed(message: message, at: currentDate())) }
        reloadWidget()
    }
}

extension CarbWidgetLogger {
    static func live(store: CarbWidget.Store) -> CarbWidgetLogger {
        CarbWidgetLogger(
            store: store,
            waitUntilReady: { try await AppReadiness.waitUntilReady() },
            // Resolved only once the app is ready: building the services while Core Data loads can crash.
            maxCarbs: { await TrioApp.resolver.resolve(SettingsManager.self)!.settings.maxCarbs },
            dose: { grams in await TrioApp.resolver.resolve(BolusOfferService.self)!.offer(grams: grams) },
            save: { grams, date in
                _ = try await CarbPresetIntentRequest().addCarbs(grams, 0, 0, date, "Via Widget", false)
            },
            bolus: { units, mayStart, report in
                await TrioApp.resolver.resolve(BolusOfferService.self)!.bolus(units, mayStart: mayStart, report: report)
            },
            reloadWidget: { WidgetCenter.shared.reloadTimelines(ofKind: CarbWidget.kind) }
        )
    }
}
