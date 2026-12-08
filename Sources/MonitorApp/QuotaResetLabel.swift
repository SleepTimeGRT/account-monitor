import Foundation
import MonitorCore

enum QuotaResetLabel {
    static func text(for window: QuotaWindow, observedAt: Date, now: Date) -> String? {
        guard let resolved = resolve(window, observedAt: observedAt) else {
            return window.resetDescription?.isEmpty == false ? "초기화 시각 확인 불가" : nil
        }
        let (reset, calendar, showDate) = resolved
        let duration = countdown(until: reset, now: now)
        guard case .remaining(let duration) = duration else { return duration.label }
        guard showDate else { return "초기화: \(duration) 남음" }
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: reset)
        guard let month = parts.month, let day = parts.day, let hour = parts.hour, let minute = parts.minute else {
            return "초기화: \(duration) 남음"
        }
        let period = hour < 12 ? "오전" : "오후"
        let displayHour = hour % 12 == 0 ? 12 : hour % 12
        return "초기화: \(month)월 \(day)일 \(period) \(displayHour):\(String(format: "%02d", minute)) · \(duration) 남음"
    }

    static func countdown(for window: QuotaWindow, observedAt: Date, now: Date) -> String? {
        guard let date = date(for: window, observedAt: observedAt) else { return nil }
        return countdown(until: date, now: now).label
    }

    private enum Countdown {
        case remaining(String), elapsed, unknown

        var label: String {
            switch self {
            case .remaining(let duration): "\(duration) 남음"
            case .elapsed: "초기화 예정 시각 지남"
            case .unknown: "초기화 시각 확인 불가"
            }
        }
    }

    private static func countdown(until reset: Date, now: Date) -> Countdown {
        let remaining = reset.timeIntervalSince(now)
        guard remaining.isFinite else { return .unknown }
        guard remaining > 0 else { return .elapsed }

        guard let totalMinutes = Int(exactly: (remaining / 60).rounded(.up)) else {
            return .unknown
        }
        let units = [(totalMinutes / 1440, "일"), (totalMinutes / 60 % 24, "시간"), (totalMinutes % 60, "분")]
        let duration = units.filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined(separator: " ")
        return .remaining(duration)
    }

    static func date(for window: QuotaWindow, observedAt: Date) -> Date? {
        resolve(window, observedAt: observedAt)?.date
    }

    private static func resolve(
        _ window: QuotaWindow, observedAt: Date
    ) -> (date: Date, calendar: Calendar, showDate: Bool)? {
        var calendar = Calendar(identifier: .gregorian)
        let reset: Date
        let showDate: Bool
        if let resetAt = window.resetAt {
            reset = resetAt
            showDate = true
        } else if let raw = window.resetDescription, !raw.isEmpty {
            if let relative = raw.wholeMatch(of: #/Resets in (?:([0-9]{1,3})d *)?(?:([0-9]{1,3})h *)?(?:([0-9]{1,3})m)?/#),
               relative.1 != nil || relative.2 != nil || relative.3 != nil {
                let minutes = (relative.1.flatMap { Int($0) } ?? 0) * 1440
                    + (relative.2.flatMap { Int($0) } ?? 0) * 60
                    + (relative.3.flatMap { Int($0) } ?? 0)
                reset = observedAt.addingTimeInterval(Double(minutes) * 60)
                showDate = false
            } else if let absolute = raw.wholeMatch(of: #/Resets (?:(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) ([0-9]{1,2}) at )?([0-9]{1,2})(?::([0-9]{2}))?\s*(am|pm)(?: \(([^()]+)\))?/#),
                      let hour = Int(absolute.3), (1...12).contains(hour) {
                if let zone = absolute.6 {
                    guard let timeZone = TimeZone(identifier: String(zone)) else { return nil }
                    calendar.timeZone = timeZone
                }
                var components = DateComponents(hour: hour % 12 + (absolute.5 == "pm" ? 12 : 0),
                                                minute: absolute.4.flatMap { Int($0) } ?? 0, second: 0)
                let searchStart: Date
                if let month = absolute.1 {
                    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
                    components.month = months.firstIndex(of: String(month)).map { $0 + 1 }
                    components.day = absolute.2.flatMap { Int($0) }
                    // The CLI omits the year. Search around the observation so December can roll into January.
                    searchStart = calendar.date(byAdding: .month, value: -6, to: observedAt) ?? observedAt
                } else {
                    searchStart = (calendar.dateInterval(of: .minute, for: observedAt)?.start ?? observedAt).addingTimeInterval(-1)
                }
                guard let date = calendar.nextDate(after: searchStart, matching: components, matchingPolicy: .strict),
                      abs(date.timeIntervalSince(observedAt)) < 184 * 86_400 else { return nil }
                reset = date
                showDate = true
            } else {
                return nil
            }
        } else {
            return nil
        }
        return (reset, calendar, showDate)
    }
}
