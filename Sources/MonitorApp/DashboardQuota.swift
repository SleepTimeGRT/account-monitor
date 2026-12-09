import Foundation
import SwiftUI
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

    static let notApplicable = "해당 없음"

    /// Text for a missing window. A complete reading without the window means the plan has no such limit;
    /// Fable is Claude-only; anything else stays unknown.
    static func absentText(_ orcaID: String, row: AccountRow) -> String {
        if row.usage?.absentWindowIDs.contains(orcaID) == true { return notApplicable }
        if orcaID == "fableWeekly", row.provider != .claude { return "—" }
        return "확인 불가"
    }

    static func absentHelp(_ orcaID: String, row: AccountRow) -> String? {
        guard row.usage?.absentWindowIDs.contains(orcaID) == true else { return nil }
        let name = orcaID == "session" ? "5시간" : (orcaID == "fableWeekly" ? "주간 Fable" : "이")
        return "최근 정상 조회에 \(name) 한도가 없어요. 이 플랜에는 해당 한도가 적용되지 않습니다."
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

    private static let seoul = TimeZone(identifier: "Asia/Seoul")!

    /// KST midnights strictly after `now` within the horizon.
    static func dayTicks(after now: Date) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = seoul
        var ticks: [Date] = []
        var day = calendar.startOfDay(for: now)
        while let next = calendar.date(byAdding: .day, value: 1, to: day), next <= now.addingTimeInterval(horizon) {
            ticks.append(next); day = next
        }
        return ticks
    }

    static func dayLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = seoul
        formatter.dateFormat = "MM/dd(E)"
        return formatter.string(from: date)
    }

    static func label(_ date: Date, includeTime: Bool = true) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = includeTime ? "MM/dd HH:mm" : "MM/dd"
        return formatter.string(from: date)
    }
}

/// Earned usage-limit resets (Codex reset credits, Claude reset grants). Unknown stays unknown, never zero.
enum ResetCreditsLabel {
    static func count(_ credits: ResetCredits?) -> String? {
        credits.map { "\($0.availableCount)장" }
    }

    static func absent(_ provider: UsageProvider) -> String {
        switch provider {
        case .claude: "—"
        case .codex: "확인 불가"
        case .antigravity: "—"
        }
    }

    static func help(_ provider: UsageProvider) -> String {
        switch provider {
        case .claude: "Claude 리셋권은 한도를 모두 썼을 때만 Orca가 확인합니다."
        case .codex: "Orca가 Codex 리셋권을 아직 보고하지 않았습니다."
        case .antigravity: "Antigravity는 리셋권이 없습니다."
        }
    }

    static func expiry(_ credits: ResetCredits?, now: Date) -> String? {
        guard let credits, credits.availableCount > 0, let next = credits.nextExpiresAt, next > now else { return nil }
        return "\(DashboardWeeklyReset.label(next)) 만료"
    }
}

/// One reset point on the shared 7-day axis.
struct ResetTimelineMarker: Identifiable {
    let id: String
    let title: String
    let date: Date
    let kind: DashboardWeeklyReset.Kind
    let color: Color
    let isPrevious: Bool
    let observedAt: Date
    let help: String

    @MainActor
    static func markers(for rows: [AccountRow], now: Date, refreshFailed: (UsageProvider) -> Bool) -> [ResetTimelineMarker] {
        rows.enumerated().flatMap { index, row -> [ResetTimelineMarker] in
            guard !row.needsSignIn, let usage = row.usage else { return [] }
            let previous = refreshFailed(row.provider) || usage.isStale(at: now)
            let title = timelineTitle(row, among: rows)
            return DashboardWeeklyReset.events(in: usage, now: now).map { event in
                ResetTimelineMarker(id: "\(row.id)|\(event.kind.rawValue)",
                                    title: event.kind == .fable ? "\(title) Fable" : title,
                                    date: event.date, kind: event.kind,
                                    color: QuotaMeterTrack.accountColor(index), isPrevious: previous,
                                    observedAt: usage.observedAt,
                                    help: [row.name, previous ? "이전 관측 · \(DashboardWeeklyReset.label(usage.observedAt)) KST" : nil]
                                        .compactMap { $0 }.joined(separator: "\n"))
            }
        }.sorted { $0.date < $1.date }
    }

    /// Short axis label: the provider plus whatever distinguishes this row (plan, then account name).
    static func timelineTitle(_ row: AccountRow, among rows: [AccountRow]) -> String {
        let siblings = rows.filter { $0.provider == row.provider }
        let plan = row.usage?.planLabel(for: row.provider)
        if siblings.count == 1 { return [row.provider.title, plan].compactMap { $0 }.joined(separator: " ") }
        let samePlan = siblings.filter { $0.usage?.planLabel(for: $0.provider) == plan }.count > 1
        if let plan, !samePlan { return "\(row.provider.title) \(plan)" }
        // Fallback names already start with the provider ("Antigravity 기본 계정"); don't repeat it.
        let name = row.compactName.hasPrefix(row.provider.title + " ")
            ? String(row.compactName.dropFirst(row.provider.title.count + 1)) : row.compactName
        return "\(row.provider.title) · \(name)"
    }
}

/// Places axis labels in at most `maxLanes` rows just above the axis. Overlapping labels slide sideways
/// (clusters stay centred on their markers) instead of stacking upward; orthogonal connectors link them back.
enum ResetTimelineLayout {
    struct Placement: Equatable {
        let lane: Int
        let labelX: CGFloat
        /// Height rank of the connector's horizontal run (0 = closest to the labels), chosen so runs never cross.
        let bendLevel: Int
    }

    static func place(_ positions: [CGFloat], labelWidth: CGFloat, width: CGFloat,
                      gap: CGFloat = 8, maxLanes: Int = 2) -> [Placement] {
        guard !positions.isEmpty else { return [] }
        let order = positions.indices.sorted { positions[$0] < positions[$1] }
        let minX = labelWidth / 2, maxX = max(labelWidth / 2, width - labelWidth / 2)
        let spacing = labelWidth + gap
        let capacity = max(1, Int(((maxX - minX) / spacing).rounded(.down)) + 1)
        let laneCount = min(maxLanes, max(1, (positions.count + capacity - 1) / capacity))

        var lanes = Array(repeating: 0, count: positions.count)
        var labelX = positions
        for lane in 0..<laneCount {
            let members = order.enumerated().filter { $0.offset % laneCount == lane }.map(\.element)
            let laneSpacing = members.count > 1 ? min(spacing, (maxX - minX) / CGFloat(members.count - 1)) : spacing
            let spread = spread(members.map { positions[$0] }, spacing: laneSpacing, minX: minX, maxX: maxX)
            for (member, x) in zip(members, spread) { lanes[member] = lane; labelX[member] = x }
        }

        // A run going right must bend lower than the runs to its left (and mirrored for left-going runs),
        // so a neighbour's vertical never cuts through it.
        var levels = Array(repeating: 0, count: positions.count)
        let rightward = order.filter { labelX[$0] - positions[$0] >= 1 }
        let leftward = order.filter { positions[$0] - labelX[$0] >= 1 }.reversed()
        for (rank, index) in rightward.enumerated() { levels[index] = rank }
        for (rank, index) in leftward.enumerated() { levels[index] = rank }
        return positions.indices.map { Placement(lane: lanes[$0], labelX: labelX[$0], bendLevel: levels[$0]) }
    }

    /// Spreads sorted centres at least `spacing` apart inside [minX, maxX], keeping each overlapping
    /// cluster centred on the mean of its markers.
    static func spread(_ desired: [CGFloat], spacing: CGFloat, minX: CGFloat, maxX: CGFloat) -> [CGFloat] {
        var clusters: [[CGFloat]] = []
        func layout(_ cluster: [CGFloat]) -> (first: CGFloat, last: CGFloat) {
            let span = spacing * CGFloat(cluster.count - 1)
            var first = cluster.reduce(0, +) / CGFloat(cluster.count) - span / 2
            first = min(max(first, minX), max(minX, maxX - span))
            return (first, first + span)
        }
        for value in desired {
            clusters.append([value])
            while clusters.count > 1, layout(clusters[clusters.count - 2]).last + spacing > layout(clusters[clusters.count - 1]).first + 0.001 {
                let last = clusters.removeLast()
                clusters[clusters.count - 1] += last
            }
        }
        return clusters.flatMap { cluster -> [CGFloat] in
            let start = layout(cluster).first
            return cluster.indices.map { start + CGFloat($0) * spacing }
        }
    }
}
