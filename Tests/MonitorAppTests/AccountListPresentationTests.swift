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

    private func makeModel(accounts: [OrcaAccount], defaults: UserDefaults? = nil) async throws -> MonitorModel {
        let snapshot = OrcaSnapshot(accounts: accounts, usageByAccountID: [:], systemUsage: nil,
                                    selectedAccountID: accounts.first?.id, warnings: [])
        let suite = "account-monitor-fixture-\(UUID())"
        let isolated = try XCTUnwrap(defaults ?? UserDefaults(suiteName: suite))
        let model = MonitorModel(orcaExecutable: "/fixture/orca", preferences: isolated,
                                 readSnapshot: { _ in snapshot }, requestSnapshot: { _ in snapshot })
        await model.refreshAutomatically()
        if defaults == nil { isolated.removePersistentDomain(forName: suite) }
        return model
    }

    private func account(_ id: String, _ email: String) -> OrcaAccount {
        OrcaAccount(id: id, email: email, needsSignIn: false, runtime: "host")
    }
}
