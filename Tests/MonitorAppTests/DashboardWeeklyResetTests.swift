import Foundation
import MonitorCore
import XCTest
@testable import MonitorApp

final class DashboardWeeklyResetTests: XCTestCase {
    func testWeeklyTimelineUsesBothProvidersAndOmitsUnreliableDates() {
        let now = Date(timeIntervalSince1970: 0)
        let fallback = UsageSnapshot(
            windows: [QuotaWindow(id: "seven_day", title: "Weekly", usedPercent: 75, resetDescription: "Resets in 4d")],
            observedAt: now, source: "fixture"
        )
        let orca = UsageSnapshot(
            windows: [QuotaWindow(id: "weekly", title: "Weekly", usedPercent: 80, resetAt: now + 7 * 86_400)],
            observedAt: now, source: "Orca"
        )

        XCTAssertEqual(DashboardWeeklyReset.date(in: fallback, now: now), now + 4 * 86_400)
        XCTAssertEqual(DashboardWeeklyReset.date(in: orca, now: now), now + 7 * 86_400)
        XCTAssertEqual(DashboardWeeklyReset.date(in: fallback, now: now + 601), now + 4 * 86_400)
        XCTAssertEqual(DashboardWeeklyReset.date(in: orca, now: now + 601), now + 7 * 86_400)

        for reset in [now, now + 7 * 86_400 + 1] {
            let usage = UsageSnapshot(
                windows: [QuotaWindow(id: "weekly", title: "Weekly", usedPercent: 80, resetAt: reset)],
                observedAt: now, source: "Orca"
            )
            XCTAssertNil(DashboardWeeklyReset.date(in: usage, now: now))
        }
    }
}
