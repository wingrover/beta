import Foundation

// Small stand-ins for the Apple-only pieces the tested files touch. Used only by LinuxTests/run.sh.

extension String {
    init(localized value: String, comment _: StaticString? = nil) { self = value }
}

/// Covers the one format the app uses, such as "1h 5m".
final class DateComponentsFormatter {
    enum UnitsStyle { case abbreviated }
    var unitsStyle = UnitsStyle.abbreviated
    var allowedUnits: NSCalendar.Unit = []

    func string(from interval: TimeInterval) -> String? {
        let minutes = Int(interval) / 60
        if minutes < 60 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
}

enum LogCategory { case service }
enum DebuggingIdentifiers { static let failed = "failed:" }
func debug(_: LogCategory, _ message: String) { print(message) }
