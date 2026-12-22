import Foundation

/// Whether Core Data and the app's services have finished starting. An intent can cold-launch the app in the
/// background and run before they have.
@MainActor enum AppReadiness {
    enum State {
        case starting
        case ready
        case failed
    }

    struct NotReadyError: Error {}

    static var state = State.starting

    /// Returns once the app is ready. Throws if starting failed, or is still going after `timeout`; iOS gives a
    /// background intent about 30 seconds in all.
    static func waitUntilReady(
        timeout: TimeInterval = 20,
        state: @MainActor () -> State = { AppReadiness.state }
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while state() != .ready {
            guard state() != .failed, Date() < deadline else { throw NotReadyError() }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
