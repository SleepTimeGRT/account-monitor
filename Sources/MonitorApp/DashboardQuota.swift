import Foundation
import MonitorCore

/// CLI and Orca use different IDs for the same quota windows.
enum PrimaryQuota: String, CaseIterable, Identifiable {
    case fiveHour, weekly

    var id: String { rawValue }
    var title: String { self == .fiveHour ? "5시간" : "주간(전체 모델)" }
    var ids: Set<String> { self == .fiveHour ? ["five_hour", "session"] : ["seven_day", "weekly"] }

    func window(in usage: UsageSnapshot?) -> QuotaWindow? {
        usage?.windows.first { ids.contains($0.id) }
    }
}

enum DashboardQuota {
    private static let fableIDs: Set<String> = ["current_week_(fable)", "fableWeekly"]
    static let comparisonIDs = PrimaryQuota.fiveHour.ids.union(PrimaryQuota.weekly.ids).union(fableIDs)

    static func fable(in usage: UsageSnapshot?) -> QuotaWindow? {
        usage?.windows.first { fableIDs.contains($0.id) }
    }

    static func remainingPercent(_ window: QuotaWindow) -> String {
        (window.remainingPercent / 100).formatted(.percent.precision(.fractionLength(0...1)))
    }
}

enum DashboardWeeklyReset {
    static let horizon: TimeInterval = 7 * 86_400
    // Orca can report the same reset a second apart across a minute boundary.
    private static let coincidentResetTolerance: TimeInterval = 1

    enum Kind: String {
        case overall, fable
    }

    struct Event {
        let kind: Kind
        let date: Date
    }

    static func events(in usage: UsageSnapshot, now: Date) -> [Event] {
        guard usage.error == nil else { return [] }
        let overall = date(for: PrimaryQuota.weekly.window(in: usage), observedAt: usage.observedAt, now: now)
        let fable = date(for: DashboardQuota.fable(in: usage), observedAt: usage.observedAt, now: now)

        var events: [Event] = []
        if let overall { events.append(Event(kind: .overall, date: overall)) }
        if let fable, overall.map({ abs(fable.timeIntervalSince($0)) > coincidentResetTolerance }) ?? true {
            events.append(Event(kind: .fable, date: fable))
        }
        return events
    }

    private static func date(for window: QuotaWindow?, observedAt: Date, now: Date) -> Date? {
        guard let window, let reset = QuotaResetLabel.date(for: window, observedAt: observedAt),
              reset > now, reset <= now.addingTimeInterval(horizon) else { return nil }
        return reset
    }

    static func label(_ date: Date, includeTime: Bool = true) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = includeTime ? "MM/dd HH:mm" : "MM/dd"
        return formatter.string(from: date)
    }
}
