import AppIntents
import Foundation
import WidgetKit

// The carb widget's buttons. This file is compiled into the app and the widget extension, but iOS runs a
// LiveActivityIntent in the app's process, launching it in the background if needed. The bodies therefore
// exist only in the app (WIDGET_EXTENSION is set on the extension target).
//
// Every button needs the phone unlocked, and none is offered to Shortcuts or Siri, where a stored automation
// could log carbs unseen.

@available(iOS 17.0, *) struct SelectWidgetCarbsIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Choose carbs"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Carbs") var grams: Int

    init() {}
    init(grams: Int) { self.grams = grams }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
            if let store = CarbWidget.Store.shared {
                store.update { $0.select(grams, maxCarbs: store.snapshot?.maxCarbs, now: Date()) }
            }
        #endif
        return .result()
    }
}

@available(iOS 17.0, *) struct AdjustWidgetCarbsIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Adjust carbs"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Change") var delta: Int

    init() {}
    init(delta: Int) { self.delta = delta }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
            if let store = CarbWidget.Store.shared {
                store.update { $0.adjust(by: delta, maxCarbs: store.snapshot?.maxCarbs, now: Date()) }
            }
        #endif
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
