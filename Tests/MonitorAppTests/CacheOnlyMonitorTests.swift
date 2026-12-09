import Foundation
import MonitorCore
import XCTest
@testable import MonitorApp

@MainActor
final class CacheOnlyMonitorTests: XCTestCase {
    func testHostAccountsUseOnlyMatchingCachedObservations() async {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let usage = UsageSnapshot(windows: [.init(id: "session", title: "5 hours", usedPercent: 25)],
                                  observedAt: observedAt, source: "orca-cache", email: nil)
        let snapshot = OrcaSnapshot(
            accounts: [
                .init(id: "a", email: "one@example.test", needsSignIn: false, runtime: "host"),
                .init(id: "b", email: "", needsSignIn: true, runtime: "host"),
                .init(id: "c", email: "remote@example.test", needsSignIn: false, runtime: "remote")
            ],
            usageByAccountID: ["a": usage, "c": usage], systemUsage: nil, selectedAccountID: "a",
            warnings: []
        )
        let requests = RequestCounter()
        let model = MonitorModel(orcaExecutable: "/fixture/orca", readSnapshot: { _ in snapshot },
                                 requestSnapshot: { _, _ in await requests.record(); return snapshot },
                                 now: { observedAt })

        await model.refreshAutomatically()

        XCTAssertEqual(model.rows.count, 2)
        XCTAssertEqual(model.selectedAccount?.usage?.observedAt, observedAt)
        XCTAssertEqual(model.selectedAccount?.usage?.windows.first?.remainingPercent, 75)
        XCTAssertTrue(model.selectedAccount?.quotaNeedsRefresh(at: observedAt + 601) == true)
        XCTAssertEqual(model.selectedAccount?.chromeEmail, "one@example.test")
        XCTAssertNil(model.rows.last?.chromeEmail)
        XCTAssertNil(model.rows.last?.usage)
        let requestCount = await requests.count
        XCTAssertEqual(requestCount, 0)
    }

    func testAutomaticRequestsOnLaunchAndWhenStaleWithCooldown() async {
        let originalDate = Date(timeIntervalSince1970: 1_800_000_000)
        var currentDate = originalDate
        let usage = UsageSnapshot(windows: [.init(id: "session", title: "5 hours", usedPercent: 25)],
                                  observedAt: originalDate, source: "orca-cache")
        let snapshot = OrcaSnapshot(accounts: [], usageByAccountID: [:], systemUsage: usage,
                                    selectedAccountID: nil, warnings: [])
        let requests = RequestCounter()
        let model = MonitorModel(
            orcaExecutable: "/fixture/orca", readSnapshot: { _ in snapshot },
            requestSnapshot: { _, _ in await requests.record(); throw URLError(.timedOut) },
            now: { currentDate }
        )

        await model.refreshAutomatically(onLaunch: true)
        currentDate = originalDate + 301
        await model.refreshAutomatically()
        currentDate = originalDate + 601
        await model.refreshAutomatically()
        currentDate = originalDate + 602
        await model.refreshAutomatically()
        // Each refresh round asks Orca once per provider (Claude, Codex, Antigravity).
        let providers = UsageProvider.allCases.count
        let automaticCount = await requests.count
        XCTAssertEqual(automaticCount, 2 * providers)

        await model.requestOrcaRefresh()
        let totalCount = await requests.count
        XCTAssertEqual(totalCount, 3 * providers)
        XCTAssertEqual(model.selectedAccount?.usage?.observedAt, originalDate)
        XCTAssertNotNil(model.notice)
    }

    func testHiddenPreferencesUsePassiveCacheForEveryTriggerUntilRestored() async throws {
        let suite = "account-monitor-refresh-fixture-\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(["managed:hidden"], forKey: "hiddenAccountIDs")
        let snapshot = OrcaSnapshot(
            accounts: [
                .init(id: "visible", email: "visible@example.test", needsSignIn: false, runtime: "host"),
                .init(id: "hidden", email: "hidden@example.test", needsSignIn: false, runtime: "host")
            ],
            usageByAccountID: [:], systemUsage: nil, selectedAccountID: "visible", warnings: []
        )
        let cacheReads = RequestCounter()
        let providerRequests = RequestCounter()
        let otherProviderRequests = RequestCounter()
        let model = MonitorModel(
            orcaExecutable: "/fixture/orca", preferences: preferences,
            readSnapshot: { _ in await cacheReads.record(); return snapshot },
            // Only Claude has a hidden account; Codex and Antigravity keep refreshing.
            requestSnapshot: { _, provider in
                if provider == .claude { await providerRequests.record() } else { await otherProviderRequests.record() }
                return snapshot
            }
        )

        await model.refreshAutomatically(onLaunch: true)
        await model.refreshAutomatically()
        await model.requestOrcaRefresh()

        let passiveCount = await cacheReads.count
        let blockedCount = await providerRequests.count
        XCTAssertEqual(passiveCount, 3)
        XCTAssertEqual(blockedCount, 0)
        let otherCount = await otherProviderRequests.count
        XCTAssertGreaterThan(otherCount, 0)
        XCTAssertEqual(model.pausedProviders, [.claude])
        XCTAssertEqual(model.partialRefreshScope, "Codex, Antigravity 새로 조회 · Claude 캐시만 읽기")
        XCTAssertEqual(model.rows.map(\.id), ["managed:visible"])
        XCTAssertNil(model.notice)

        model.setAccountHidden(try XCTUnwrap(model.hiddenAccounts.first), hidden: false)
        XCTAssertNil(model.partialRefreshScope)
        XCTAssertEqual(model.rows.map(\.id), ["managed:visible", "managed:hidden"])
        await model.requestOrcaRefresh()
        let restoredCount = await providerRequests.count
        XCTAssertEqual(restoredCount, 1)
    }

    func testAllHiddenOrMissingRosterStillBlocksProviderAndRestoreAllClearsPreference() async throws {
        let suite = "account-monitor-refresh-fixture-\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(["managed:current", "managed:not-in-snapshot"], forKey: "hiddenAccountIDs")
        let snapshot = OrcaSnapshot(
            accounts: [.init(id: "current", email: "current@example.test", needsSignIn: false, runtime: "host")],
            usageByAccountID: [:], systemUsage: nil, selectedAccountID: "current", warnings: []
        )
        let requests = RequestCounter()
        let model = MonitorModel(orcaExecutable: "/fixture/orca", preferences: preferences,
                                 readSnapshot: { _ in snapshot },
                                 requestSnapshot: { _, provider in
                                     if provider == .claude { await requests.record() }
                                     return snapshot
                                 })
        await model.refreshAutomatically(onLaunch: true)
        await model.requestOrcaRefresh()
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertEqual(model.hiddenAccountCount, 2)

        model.setAccountHidden(try XCTUnwrap(model.hiddenAccounts.first), hidden: false)
        await model.requestOrcaRefresh()
        let blockedCount = await requests.count
        XCTAssertEqual(blockedCount, 0)
        XCTAssertTrue(model.hasHiddenAccounts)
        XCTAssertEqual(model.rows.map(\.id), ["managed:current"])

        model.restoreAllHiddenAccounts()
        await model.requestOrcaRefresh()
        let restoredCount = await requests.count
        XCTAssertEqual(restoredCount, 1)
        XCTAssertFalse(model.hasHiddenAccounts)
        XCTAssertTrue(preferences.stringArray(forKey: "hiddenAccountIDs")?.isEmpty ?? true)
    }

    func testHiddenCodexAccountPausesOnlyCodexRefresh() async throws {
        let suite = "account-monitor-refresh-fixture-\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(["codex:managed:x"], forKey: "hiddenAccountIDs")
        let codex = ProviderAccounts(provider: .codex,
                                     accounts: [.init(id: "x", email: "x@example.test", needsSignIn: false, runtime: "host")],
                                     usageByAccountID: [:], systemUsage: nil, selectedAccountID: nil)
        let snapshot = OrcaSnapshot(accounts: [.init(id: "a", email: "a@example.test", needsSignIn: false, runtime: "host")],
                                    usageByAccountID: [:], systemUsage: nil, selectedAccountID: "a", warnings: [], others: [codex])
        let requested = ProviderRecorder()
        let model = MonitorModel(orcaExecutable: "/fixture/orca", preferences: preferences,
                                 readSnapshot: { _ in snapshot },
                                 requestSnapshot: { _, provider in await requested.record(provider); return snapshot })
        await model.requestOrcaRefresh()
        let providers = await requested.providers
        XCTAssertEqual(providers, [.claude, .antigravity])
        XCTAssertEqual(model.pausedProviders, [.codex])
        XCTAssertEqual(model.rows.map(\.id), ["managed:a"])
    }

    func testCacheFailureDoesNotPublishAccountDetailsFromErrors() async {
        struct SensitiveError: LocalizedError {
            var errorDescription: String? { "raw runtime reply" }
        }
        let model = MonitorModel(orcaExecutable: "/fixture/orca", readSnapshot: { _ in throw SensitiveError() })

        await model.refreshAutomatically()

        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertNotNil(model.notice)
        XCTAssertFalse(model.notice?.contains("raw runtime reply") == true)
        XCTAssertNil(model.lastCheckedAt)
    }
}

private actor ProviderRecorder {
    private(set) var providers: [UsageProvider] = []
    func record(_ provider: UsageProvider) { providers.append(provider) }
}

private actor RequestCounter {
    private(set) var count = 0

    func record() { count += 1 }
}
