import AppIntents
import Foundation
import WidgetKit

// The carb widget's buttons, compiled into the app and the widget extension.
//
// Choosing an amount is a plain AppIntent, which iOS runs in the extension: waiting for the app to wake took
// 5 of the 10 seconds. "Log" is a LiveActivityIntent, which iOS runs in the app's process, launching it in the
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
            store.choose { $0.select(grams, maxCarbs: store.snapshot?.maxCarbs, now: Date()) }
        }
        return .result()
    }
}

@available(iOS 17.0, *) struct AdjustWidgetCarbsIntent: AppIntent {
    static var title: LocalizedStringResource = "Adjust carbs"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Change") var delta: Int

    init() {}
    init(delta: Int) { self.delta = delta }

    func perform() async throws -> some IntentResult {
        if let store = CarbWidget.Store.shared {
            store.choose { $0.adjust(by: delta, maxCarbs: store.snapshot?.maxCarbs, now: Date()) }
        }
        return .result()
    }
}

@available(iOS 17.0, *) struct LogWidgetCarbsIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Log carbs"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Selection") var selectionID: String

    init() {}
    init(selectionID: String) { self.selectionID = selectionID }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
            // Taken before anything is awaited: a cold launch must not count against the 10 seconds.
            let tappedAt = Date()
            if let store = CarbWidget.Store.shared {
                await CarbWidgetLogger.live(store: store).log(selectionID: selectionID, tappedAt: tappedAt)
            }
        #endif
        return .result()
    }
}
