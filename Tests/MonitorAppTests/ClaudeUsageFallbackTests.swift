import Foundation
import MonitorCore
import XCTest
@testable import MonitorApp

@MainActor
final class ClaudeUsageFallbackTests: XCTestCase {
    func testCLIRefreshesOnlyVisibleClaudeAccountsAndPreservesOtherProviderCache() async throws {
        let suite = "account-monitor-cli-fallback-\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(["managed:hidden"], forKey: "hiddenAccountIDs")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(observedAt: now - 900)
        let requests = FallbackRequests()
        let model = MonitorModel(
            orcaExecutable: "/fixture/orca", preferences: preferences,
            readSnapshot: { _ in snapshot },
            requestSnapshot: { _, provider in
                await requests.record(provider: provider)
                return snapshot
            },
            readClaudeUsage: { account in
                await requests.record(account: account)
                return UsageSnapshot(windows: [.init(id: "session", title: "5 hours", usedPercent: 45)],
                                     observedAt: now, source: "Claude CLI /usage", email: account.email)
            },
            now: { now }
        )

        await model.requestOrcaRefresh()

        let requestedProviders = await requests.providers
        let requestedAccounts = await requests.accounts
        XCTAssertEqual(requestedProviders, [.codex, .antigravity])
        XCTAssertEqual(requestedAccounts.map(\.accountID), ["visible"])
        XCTAssertEqual(requestedAccounts.map(\.email), ["visible@example.test"])
        XCTAssertEqual(model.rows.map(\.id), ["managed:visible", "codex:managed:codex"])
        let visible = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(visible.usage?.windows.first?.usedPercent, 45)
        XCTAssertEqual(visible.usage?.observedAt, now)
        XCTAssertEqual(visible.usage?.source, "Claude CLI /usage")
        XCTAssertFalse(model.isCached(visible, at: now))
        let codex = try XCTUnwrap(model.rows.last)
        XCTAssertEqual(codex.usage?.windows.first?.usedPercent, 70)
        XCTAssertEqual(codex.usage?.source, "orca-cache")
        XCTAssertEqual(codex.usage?.observedAt, now - 900)
    }

    func testRestartRestoresKnownVisibleClaudeAccountsWhenOrcaIsUnavailable() async throws {
        let suite = "account-monitor-cli-fallback-\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(["managed:hidden"], forKey: "hiddenAccountIDs")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(observedAt: now - 900)
        let initial = MonitorModel(
            orcaExecutable: "/fixture/orca", preferences: preferences,
            readSnapshot: { _ in snapshot }, requestSnapshot: { _, _ in snapshot },
            readClaudeUsage: { account in
                UsageSnapshot(windows: [.init(id: "session", title: "5 hours", usedPercent: 30)],
                              observedAt: now, source: "Claude CLI /usage", email: account.email)
            }, now: { now }
        )
        await initial.refreshAutomatically(onLaunch: true)

        let requests = FallbackRequests()
        let restarted = MonitorModel(
            orcaExecutable: "/fixture/orca", preferences: preferences,
            readSnapshot: { _ in throw URLError(.cannotConnectToHost) },
            requestSnapshot: { _, provider in
                await requests.record(provider: provider)
                throw URLError(.cannotConnectToHost)
            },
            readClaudeUsage: { account in
                await requests.record(account: account)
                return UsageSnapshot(windows: [.init(id: "session", title: "5 hours", usedPercent: 55)],
                                     observedAt: now + 60, source: "Claude CLI /usage", email: account.email)
            }, now: { now + 60 }
        )

        await restarted.refreshAutomatically(onLaunch: true)

        let requestedProviders = await requests.providers
        let requestedAccounts = await requests.accounts
        XCTAssertTrue(requestedProviders.isEmpty)
        XCTAssertEqual(requestedAccounts.map(\.accountID), ["visible"])
        XCTAssertEqual(restarted.rows.map(\.id), ["managed:visible"])
        XCTAssertEqual(restarted.hiddenAccounts.map(\.id), ["managed:hidden"])
        let visible = try XCTUnwrap(restarted.rows.first)
        XCTAssertEqual(visible.usage?.windows.first?.usedPercent, 55)
        XCTAssertEqual(visible.usage?.observedAt, now + 60)
        XCTAssertFalse(restarted.isCached(visible, at: now + 60))
    }

    func testMismatchedCLIIdentityCannotReplaceTheAccountsCachedUsage() async throws {
        let suite = "account-monitor-cli-fallback-\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(["managed:hidden"], forKey: "hiddenAccountIDs")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(observedAt: now - 900)
        let model = MonitorModel(
            orcaExecutable: "/fixture/orca", preferences: preferences,
            readSnapshot: { _ in snapshot }, requestSnapshot: { _, _ in snapshot },
            readClaudeUsage: { _ in
                UsageSnapshot(windows: [.init(id: "session", title: "5 hours", usedPercent: 99)],
                              observedAt: now, source: "Claude CLI /usage", email: "other@example.test")
            }, now: { now }
        )

        await model.requestOrcaRefresh()

        let visible = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(visible.usage?.windows.first?.usedPercent, 20)
        XCTAssertEqual(visible.usage?.observedAt, now - 900)
        XCTAssertEqual(visible.usage?.source, "orca-cache")
        XCTAssertTrue(model.isCached(visible, at: now))
        XCTAssertNotNil(model.notice)
    }

    private func makeSnapshot(observedAt: Date) -> OrcaSnapshot {
        let oldUsage = UsageSnapshot(windows: [.init(id: "session", title: "5 hours", usedPercent: 20)],
                                     observedAt: observedAt, source: "orca-cache", email: "visible@example.test")
        let codexUsage = UsageSnapshot(windows: [.init(id: "weekly", title: "7 days", usedPercent: 70)],
                                       observedAt: observedAt, source: "orca-cache", email: "codex@example.test")
        let codex = ProviderAccounts(
            provider: .codex,
            accounts: [.init(id: "codex", email: "codex@example.test", needsSignIn: false, runtime: "host")],
            usageByAccountID: ["codex": codexUsage], systemUsage: nil, selectedAccountID: "codex"
        )
        return OrcaSnapshot(
            accounts: [
                .init(id: "visible", email: "visible@example.test", needsSignIn: false, runtime: "host"),
                .init(id: "hidden", email: "hidden@example.test", needsSignIn: false, runtime: "host")
            ], usageByAccountID: ["visible": oldUsage], systemUsage: nil,
            selectedAccountID: "visible", warnings: [], others: [codex]
        )
    }
}

private actor FallbackRequests {
    private(set) var providers: [UsageProvider] = []
    private(set) var accounts: [ClaudeUsageAccount] = []

    func record(provider: UsageProvider) { providers.append(provider) }
    func record(account: ClaudeUsageAccount) { accounts.append(account) }
}
