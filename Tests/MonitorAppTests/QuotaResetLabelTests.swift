import Foundation
import MonitorCore
import XCTest
@testable import MonitorApp

final class QuotaResetLabelTests: XCTestCase {
    private let observed = ISO8601DateFormatter().date(from: "2026-11-16T16:39:00Z")!

    func testCLIResetFormats() {
        XCTAssertEqual(label("Resets Nov 19 at 8:59pm (Asia/Seoul)"), "초기화: 11월 19일 오후 8:59 · 2일 19시간 20분 남음")
        XCTAssertEqual(label("Resets 3:39am (Asia/Seoul)"), "초기화: 11월 17일 오전 3:39 · 2시간 남음")
        XCTAssertEqual(label("Resets in 3h 10m"), "초기화: 3시간 10분 남음")
        XCTAssertEqual(label("Resets 3:39am (Bad/Zone)"), "초기화 시각 확인 불가")
    }

    func testCountdownUsesObservationForRelativeCLIText() {
        XCTAssertEqual(label("Resets in 50m", after: 30 * 60), "초기화: 20분 남음")
        XCTAssertEqual(label("Resets in 50m", after: 50 * 60), "초기화 예정 시각 지남")
    }

    func testTimeOnlyCanCrossMidnight() {
        XCTAssertEqual(label("Resets 12am (Asia/Seoul)"), "초기화: 11월 18일 오전 12:00 · 22시간 21분 남음")
    }

    private func label(_ description: String, after seconds: TimeInterval = 0) -> String? {
        let window = QuotaWindow(id: "five_hour", title: "Session", usedPercent: 10, resetDescription: description)
        return QuotaResetLabel.text(for: window, observedAt: observed, now: observed.addingTimeInterval(seconds))
    }
}
