import AppIntents
import Foundation
import WidgetKit

// The carb widget's buttons, compiled into the app and the widget extension.
//
// Choosing an amount is a plain AppIntent, which iOS runs in the extension: waiting for the app to wake took
// 5 seconds. "Log" is a LiveActivityIntent, which iOS runs in the app's process, launching it in the
// background if needed, so its body exists only in the app (WIDGET_EXTENSION is set on the extension target).
//
// Every button needs the phone unlocked, and none is offered to Shortcuts or Siri, where a stored automation
// could log carbs unseen.

@available(iOS 17.0, *) struct SelectWidgetCarbsIntent: AppIntent {
    static var title: LocalizedStringResource = "Choose carbs"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Carbs") var grams: Int

    init() {}
    init(grams: Int) { self.grams = grams }

    func perform() async throws -> some IntentResult {
        if let store = CarbWidget.Store.shared {
            let snapshot = store.snapshot
            let now = Date()
            store.choose {
                $0.select(grams, offer: snapshot?.offer(grams: grams, at: now), maxCarbs: snapshot?.maxCarbs, now: now)
            }
        }
        return .result()
    }
}

@available(iOS 17.0, *) struct LogWidgetCarbsIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Log carbs"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Selection") var selectionID: String
    /// False unless the button showed a dose, so a button without this value can only log carbs.
    @Parameter(title: "With bolus", default: false) var withBolus: Bool

    init() {}
    init(selectionID: String, withBolus: Bool) {
        self.selectionID = selectionID
        self.withBolus = withBolus
    }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
            // Taken before anything is awaited: a cold launch must not count against the 30 seconds.
            let tappedAt = Date()
            if let store = CarbWidget.Store.shared {
                await CarbWidgetLogger.live(store: store)
                    .log(selectionID: selectionID, withBolus: withBolus, tappedAt: tappedAt)
            }
        #endif
        return .result()
    }
}
