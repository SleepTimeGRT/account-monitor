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

    func testTimelineLabelsSlideSidewaysInOneLaneWhenTheyFit() {
        // 100pt labels, 8pt gap, 1000pt axis.
        let apart = ResetTimelineLayout.place([100, 500, 900], labelWidth: 100, width: 1000)
        XCTAssertEqual(apart.map(\.lane), [0, 0, 0])
        XCTAssertEqual(apart.map(\.labelX), [100, 500, 900])

        // Two markers 10pt apart: the pair stays centred on them and spreads to the label spacing.
        let close = ResetTimelineLayout.place([400, 410], labelWidth: 100, width: 1000)
        XCTAssertEqual(close.map(\.lane), [0, 0])
        XCTAssertEqual(close.map(\.labelX), [351, 459])
        XCTAssertTrue(close.allSatisfy { $0.bendLevel == 0 })

        // Input order is preserved, and labels never leave the axis.
        let edge = ResetTimelineLayout.place([995, 990], labelWidth: 100, width: 1000)
        XCTAssertEqual(edge.map(\.labelX), [950, 842])
    }

    func testCrowdedTimelineUsesAtMostTwoLanesWithoutOverlap() {
        let positions: [CGFloat] = (0..<12).map { 100 + CGFloat($0) * 30 }
        let placed = ResetTimelineLayout.place(positions, labelWidth: 100, width: 1000)
        XCTAssertEqual(Set(placed.map(\.lane)), [0, 1])
        for lane in [0, 1] {
            let xs = placed.filter { $0.lane == lane }.map(\.labelX).sorted()
            XCTAssertTrue(zip(xs, xs.dropFirst()).allSatisfy { $1 - $0 >= 108 - 0.001 }, "\(xs)")
            XCTAssertTrue(xs.allSatisfy { $0 >= 50 && $0 <= 950 })
        }
    }

    func testConnectorRunsGoingTheSameWayBendAtDistinctHeights() {
        // Three markers crowding together: the right-going runs nest so none crosses a neighbour's vertical.
        let placed = ResetTimelineLayout.place([100, 105, 110], labelWidth: 100, width: 1000)
        XCTAssertEqual(placed.map(\.labelX), [50, 158, 266])
        XCTAssertEqual(placed[1].bendLevel, 0)
        XCTAssertEqual(placed[2].bendLevel, 1)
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
