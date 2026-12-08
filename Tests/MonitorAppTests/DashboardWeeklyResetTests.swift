import Foundation
import MonitorCore
import XCTest
@testable import MonitorApp

final class DashboardWeeklyResetTests: XCTestCase {
    func testFableResetAppearsSeparatelyOnlyWhenDifferent() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let overall = now + 3 * 86_400
        let fable = now + 2 * 86_400
        for (fableDate, expectedKinds, expectedDates) in [
            (fable, [DashboardWeeklyReset.Kind.overall, .fable], [overall, fable]),
            (overall, [.overall], [overall]),
            (overall - 1, [.overall], [overall]),
            (overall + 1, [.overall], [overall]),
            (overall - 60, [.overall, .fable], [overall, overall - 60]),
            (now, [.overall], [overall]),
            (now + 8 * 86_400, [.overall], [overall])
        ] {
            let usage = UsageSnapshot(windows: [
                QuotaWindow(id: "weekly", title: "Weekly", usedPercent: 75, resetAt: overall),
                QuotaWindow(id: "fableWeekly", title: "Fable", usedPercent: 80, resetAt: fableDate)
            ], observedAt: now - 900, source: "fixture")
            let resets = DashboardWeeklyReset.events(in: usage, now: now)
            XCTAssertEqual(resets.map(\.kind), expectedKinds)
            XCTAssertEqual(resets.map(\.date), expectedDates)
        }
    }

    func testFableResetAppearsWhenOverallResetIsUnavailable() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let usage = UsageSnapshot(windows: [
            QuotaWindow(id: "weekly", title: "Weekly", usedPercent: 75),
            QuotaWindow(id: "fableWeekly", title: "Fable", usedPercent: 80, resetAt: now + 86_400)
        ], observedAt: now, source: "fixture")
        let resets = DashboardWeeklyReset.events(in: usage, now: now)
        XCTAssertEqual(resets.map(\.kind), [.fable])
        XCTAssertEqual(resets.map(\.date), [now + 86_400])
    }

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

        XCTAssertEqual(DashboardWeeklyReset.events(in: fallback, now: now).map(\.date), [now + 4 * 86_400])
        XCTAssertEqual(DashboardWeeklyReset.events(in: orca, now: now).map(\.date), [now + 7 * 86_400])
        XCTAssertEqual(DashboardWeeklyReset.events(in: fallback, now: now + 601).map(\.date), [now + 4 * 86_400])
        XCTAssertEqual(DashboardWeeklyReset.events(in: orca, now: now + 601).map(\.date), [now + 7 * 86_400])

        for reset in [now, now + 7 * 86_400 + 1] {
            let usage = UsageSnapshot(
                windows: [QuotaWindow(id: "weekly", title: "Weekly", usedPercent: 80, resetAt: reset)],
                observedAt: now, source: "Orca"
            )
            XCTAssertTrue(DashboardWeeklyReset.events(in: usage, now: now).isEmpty)
        }
    }

    func testTimelineLabelsStackOnlyWhenTheyWouldOverlap() {
        // Positions in points; labels are 100pt wide.
        XCTAssertEqual(ResetTimelineLayout.lanes(for: [0, 300, 600], labelWidth: 100), [0, 0, 0])
        XCTAssertEqual(ResetTimelineLayout.lanes(for: [100, 150, 200, 400], labelWidth: 100), [0, 1, 2, 0])
        // Unsorted input keeps its own order in the result.
        XCTAssertEqual(ResetTimelineLayout.lanes(for: [150, 100], labelWidth: 100), [1, 0])
    }

    func testDayTicksAreKSTMidnightsWithinSevenDays() {
        // 2026-12-08 14:17 KST
        let now = Date(timeIntervalSince1970: 1_796_707_020)
        let ticks = DashboardWeeklyReset.dayTicks(after: now)
        XCTAssertEqual(ticks.count, 7)
        XCTAssertEqual(DashboardWeeklyReset.dayLabel(ticks[0]), "12/09(수)")
        XCTAssertEqual(DashboardWeeklyReset.label(ticks[0]), "12/09 00:00")
        XCTAssertTrue(ticks.allSatisfy { $0 > now && $0 <= now + DashboardWeeklyReset.horizon })
    }
}
