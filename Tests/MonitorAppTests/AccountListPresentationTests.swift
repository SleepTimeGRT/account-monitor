import Foundation
import MonitorCore
import XCTest
@testable import MonitorApp

@MainActor
final class AccountListPresentationTests: XCTestCase {
    func testSharedDomainsAreOmittedOnlyWhenShortNamesStayDistinct() async throws {
        let model = try await makeModel(accounts: [
            account("a", "alpha@shared.example.test"),
            account("b", "beta@shared.example.test"),
            account("c", "gamma@shared.example.test"),
            account("d", "beta@other.example.test")
        ])
        XCTAssertEqual(model.rows.map(\.compactName), [
            "alpha", "beta@shared.example.test", "gamma", "beta@other.example.test"
        ])
        XCTAssertEqual(model.rows.first?.name, "alpha@shared.example.test")
    }

    func testSingleGmailDomainIsOmittedOnlyWhenShortNameIsDistinct() async throws {
        let gmail = account("a", "alpha@GMAIL.COM")
        let model = try await makeModel(accounts: [gmail, account("b", "beta@example.test")])
        XCTAssertEqual(model.rows.map(\.compactName), ["alpha", "beta@example.test"])
        XCTAssertEqual(model.rows.first?.name, "alpha@GMAIL.COM")

        let collision = try await makeModel(accounts: [gmail, account("b", "ALPHA@example.test")])
        XCTAssertEqual(collision.rows.map(\.compactName), ["alpha@GMAIL.COM", "ALPHA@example.test"])
    }

    func testHiddenAccountIsExcludedFromRowsAndSelectionUntilRestored() async throws {
        let suite = "account-monitor-fixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let accounts = [account("a", "alpha@example.test"), account("b", "beta@example.test")]
        let first = try await makeModel(accounts: accounts, defaults: defaults)
        first.setAccountHidden(try XCTUnwrap(first.selectedAccount), hidden: true)

        let reloaded = try await makeModel(accounts: accounts, defaults: defaults)
        XCTAssertEqual(reloaded.rows.map(\.id), ["managed:b"])
        XCTAssertNil(reloaded.selectedAccount)
        XCTAssertEqual(reloaded.hiddenAccounts.map(\.id), ["managed:a"])
        reloaded.setAccountHidden(try XCTUnwrap(reloaded.hiddenAccounts.first), hidden: false)
        XCTAssertEqual(reloaded.rows.map(\.id), ["managed:a", "managed:b"])
        XCTAssertEqual(reloaded.selectedAccount?.id, "managed:a")
    }

    func testSystemDefaultNeedsKnownEmailToOfferCLI() async {
        for email in [nil, "system@example.test"] as [String?] {
            let snapshot = OrcaSnapshot(accounts: [], usageByAccountID: [:],
                                        systemUsage: UsageSnapshot(windows: [], observedAt: .now, source: "orca", email: email),
                                        selectedAccountID: nil, warnings: [])
            let model = MonitorModel(orcaExecutable: "/fixture/orca",
                                     readSnapshot: { _ in snapshot }, requestSnapshot: { _, _ in snapshot })
            await model.refreshAutomatically()
            XCTAssertEqual(model.selectedAccount?.canOpenCLI, email != nil)
            XCTAssertNil(model.selectedAccount?.orcaAccountID)
        }
    }

    func testProviderRowsKeepSeparateIDsActionsAndRefreshFailures() async throws {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let usage = UsageSnapshot(windows: [.init(id: "weekly", title: "7 days", usedPercent: 50)],
                                  observedAt: observedAt, source: "orca-cache", email: "same@example.test",
                                  resetCredits: ResetCredits(availableCount: 2))
        let codex = ProviderAccounts(provider: .codex, accounts: [account("x", "x@example.test")],
                                     usageByAccountID: ["x": usage], systemUsage: usage, selectedAccountID: nil)
        let antigravity = ProviderAccounts(provider: .antigravity, accounts: [], usageByAccountID: [:],
                                           systemUsage: usage, selectedAccountID: nil)
        let snapshot = OrcaSnapshot(accounts: [account("a", "a@example.test")], usageByAccountID: ["a": usage],
                                    systemUsage: usage, selectedAccountID: nil, warnings: [], others: [codex, antigravity])
        let suite = "account-monitor-fixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = MonitorModel(orcaExecutable: "/fixture/orca", preferences: defaults,
                                 readSnapshot: { _ in snapshot },
                                 requestSnapshot: { _, provider in
                                     if provider == .codex { throw URLError(.timedOut) }
                                     return snapshot
                                 },
                                 now: { observedAt })
        await model.refreshAutomatically(onLaunch: true)

        XCTAssertEqual(model.rows.map(\.id), ["system", "managed:a", "codex:system", "codex:managed:x", "antigravity:system"])
        XCTAssertEqual(model.providerSections.map(\.provider), [.claude, .codex, .antigravity])
        XCTAssertEqual(model.selectedAccount?.id, "system")
        let codexSystem = try XCTUnwrap(model.rows.first { $0.id == "codex:system" })
        XCTAssertFalse(codexSystem.canOpenCLI)
        XCTAssertTrue(codexSystem.canOpenChrome)
        XCTAssertEqual(codexSystem.preferenceID, "codex:system:same@example.test")
        XCTAssertFalse(try XCTUnwrap(model.rows.last).canOpenChrome)
        XCTAssertEqual(codexSystem.usage?.resetCredits?.availableCount, 2)
        // Only the provider whose refresh failed is marked as a previous observation.
        XCTAssertTrue(model.isCached(codexSystem, at: observedAt))
        XCTAssertFalse(model.isCached(try XCTUnwrap(model.selectedAccount), at: observedAt))
        XCTAssertEqual(model.failedProviders, [.codex])
        XCTAssertTrue(model.notice?.contains("Codex") == true)

        model.setAccountHidden(codexSystem, hidden: true)
        XCTAssertTrue(model.rows.contains { $0.id == "system" })
        XCTAssertFalse(model.rows.contains { $0.id == "codex:system" })
    }

    private func makeModel(accounts: [OrcaAccount], defaults: UserDefaults? = nil) async throws -> MonitorModel {
        let snapshot = OrcaSnapshot(accounts: accounts, usageByAccountID: [:], systemUsage: nil,
                                    selectedAccountID: accounts.first?.id, warnings: [])
        let suite = "account-monitor-fixture-\(UUID())"
        let isolated = try XCTUnwrap(defaults ?? UserDefaults(suiteName: suite))
        let model = MonitorModel(orcaExecutable: "/fixture/orca", preferences: isolated,
                                 readSnapshot: { _ in snapshot }, requestSnapshot: { _, _ in snapshot })
        await model.refreshAutomatically()
        if defaults == nil { isolated.removePersistentDomain(forName: suite) }
        return model
    }

    private func account(_ id: String, _ email: String) -> OrcaAccount {
        OrcaAccount(id: id, email: email, needsSignIn: false, runtime: "host")
    }
}
