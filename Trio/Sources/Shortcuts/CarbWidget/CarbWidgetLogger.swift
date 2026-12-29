import Foundation
import WidgetKit

/// Turns one tap on the widget's "Log X g" into at most one carb entry, and always records what happened.
struct CarbWidgetLogger {
    let store: CarbWidget.Store
    let waitUntilReady: () async throws -> Void
    let maxCarbs: () async -> Decimal
    let save: (_ grams: Int, _ date: Date) async throws -> Void
    var reloadWidget: () -> Void = {}
    var currentDate: () -> Date = { Date() }

    func log(selectionID: String, tappedAt: Date) async {
        // Claimed before the first await, so a double tap finds nothing left to log.
        let claim = store.update { $0.claim(id: selectionID, now: tappedAt) }
        reloadWidget()

        let selection: CarbWidget.Selection
        switch claim {
        case let .claimed(claimed): selection = claimed
        case .alreadyClaimed: return
        case .expired: return reject(String(localized: "Not logged: the choice expired. Choose again."))
        case .superseded: return reject(String(localized: "Not logged: the amount changed. Choose again."))
        }

        do {
            try await waitUntilReady()
        } catch {
            return fail(selection, String(localized: "\(selection.grams) g not logged: Beta could not start. Open Beta."))
        }

        let limit = await maxCarbs()
        guard CarbWidget.isAllowed(selection.grams, maxCarbs: limit) else {
            return fail(
                selection,
                String(localized: "\(selection.grams) g not logged: max carbs is \(limit.formatted()) g.")
            )
        }

        // iOS can suspend the app during a slow start and resume it much later. Too late means no entry.
        guard store.state.maySave(id: selection.id, now: currentDate()) else {
            return fail(selection, String(localized: "\(selection.grams) g not logged: Beta took too long to start. Try again."))
        }

        do {
            try await save(selection.grams, tappedAt)
        } catch {
            debug(.service, "\(DebuggingIdentifiers.failed) Carb widget could not save \(selection.grams) g: \(error)")
            return fail(selection, String(localized: "\(selection.grams) g not logged: saving failed. Open Beta."))
        }
        store.update { $0.finish(id: selection.id, .logged(grams: selection.grams, at: tappedAt)) }
        reloadWidget()
    }

    private func fail(_ selection: CarbWidget.Selection, _ message: String) {
        store.update { $0.finish(id: selection.id, .failed(message: message, at: currentDate())) }
        reloadWidget()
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
            save: { grams, date in
                _ = try await CarbPresetIntentRequest().addCarbs(grams, 0, 0, date, "Via Widget", false)
            },
            reloadWidget: { WidgetCenter.shared.reloadTimelines(ofKind: CarbWidget.kind) }
        )
    }
}
