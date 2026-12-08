import XCTest
@testable import MonitorCore

// Fabricated values with the pinned Orca account-list JSON shape. No user data.
final class OrcaSnapshotTests: XCTestCase {
    private func parse(_ json: String) throws -> OrcaSnapshot { try OrcaSnapshotParser.parse(Data(json.utf8)) }

    func testManagedHostTargetMapsOnlyExplicitSelectionAndRetainsInactiveCache() throws {
        let value = try parse(#"""
        {"ok":true,"result":{"claude":{"accounts":[{"id":"a","email":"a@example.test","needsSignIn":true,"managedAuthRuntime":"host"},{"id":"b","email":"b@example.test"}],"activeAccountId":"b","activeAccountIdsByRuntime":{"host":"a"}},"rateLimits":{"claudeTarget":{"runtime":"host","wslDistro":null},"claude":{"session":{"usedPercent":0,"resetsAt":1800000000000},"weekly":null,"updatedAt":1700000000000,"status":"ok","error":null,"usageMetadata":{"source":"oauth"}},"inactiveClaudeAccounts":[{"accountId":"b","updatedAt":1700000005000,"rateLimits":{"session":null,"weekly":{"usedPercent":100,"resetsAt":1800000000,"resetDescription":"Thursday"},"updatedAt":1700000000,"status":"error","error":"cached token unavailable","usageMetadata":{"lastSuccessfulSource":"cli"}}}]}}}
        """#)
        XCTAssertEqual(value.selectedAccountID, "a")
        XCTAssertTrue(try XCTUnwrap(value.accounts.first).needsSignIn)
        XCTAssertNil(value.systemUsage)
        let active = try XCTUnwrap(value.usageByAccountID["a"])
        XCTAssertEqual(active.windows.map(\.remainingPercent), [100])
        XCTAssertEqual(active.observedAt.timeIntervalSince1970, 1700000000)
        XCTAssertTrue(active.source.contains("oauth"))
        let inactive = try XCTUnwrap(value.usageByAccountID["b"])
        XCTAssertEqual(inactive.observedAt, active.observedAt)
        XCTAssertEqual(inactive.windows.map(\.remainingPercent), [0])
        XCTAssertEqual(inactive.windows[0].resetAt?.timeIntervalSince1970, 1800000000)
        XCTAssertEqual(inactive.error, "cached token unavailable")
    }

    func testSystemTargetIsNotAssignedToAnyManagedAccount() throws {
        let value = try parse(#"""
        {"result":{"claude":{"accounts":[{"id":"a","email":"a@example.test"}],"activeAccountId":null,"systemDefaultEmail":"system@example.test"},"rateLimits":{"claudeTarget":{"runtime":"host"},"claude":{"session":{"usedPercent":43},"updatedAt":1700000000,"status":"ok"}}}}
        """#)
        XCTAssertNil(value.selectedAccountID)
        XCTAssertTrue(value.usageByAccountID.isEmpty)
        XCTAssertEqual(value.systemUsage?.email, "system@example.test")
    }

    func testWrongRuntimeOrMissingTargetNeverClaimsLocalManagedUsage() throws {
        for target in [#""claudeTarget":{"runtime":"wsl","wslDistro":"Ubuntu"},"#, ""] {
            let value = try parse("{\"result\":{\"claude\":{\"accounts\":[{\"id\":\"a\",\"email\":\"a@example.test\"}],\"activeAccountId\":\"a\"},\"rateLimits\":{\(target)\"claude\":{\"weekly\":{\"usedPercent\":1},\"updatedAt\":1700000000,\"status\":\"ok\"}}}}")
            XCTAssertTrue(value.usageByAccountID.isEmpty)
            XCTAssertNil(value.systemUsage)
            XCTAssertFalse(value.warnings.isEmpty)
        }
    }

    func testPartialInvalidAndUnknownFieldsDoNotInventQuotaOrFreshness() throws {
        let value = try parse(#"""
        {"result":{"newField":42,"claude":{"accounts":[{"id":"a","email":"a@example.test"}],"activeAccountId":"a"},"rateLimits":{"claudeTarget":{"runtime":"host"},"claude":{"session":{"usedPercent":-1},"weekly":{"usedPercent":101},"monthly":{"usedPercent":"10"},"status":"unavailable","error":null}}}}
        """#)
        let snapshot = try XCTUnwrap(value.usageByAccountID["a"])
        XCTAssertEqual(snapshot.windows, [])
        XCTAssertEqual(snapshot.observedAt, Date(timeIntervalSince1970: 0))
        XCTAssertNotNil(snapshot.error)
        XCTAssertFalse(value.warnings.isEmpty)
    }

    func testDuplicateOrUnknownIDsDoNotReceiveUsage() throws {
        let value = try parse(#"""
        {"result":{"claude":{"accounts":[{"id":"a","email":"a@example.test"},{"id":"a","email":"other@example.test"}],"activeAccountId":"a"},"rateLimits":{"claudeTarget":{"runtime":"host"},"claude":{"session":{"usedPercent":10},"updatedAt":1700000000},"inactiveClaudeAccounts":[{"accountId":"missing","rateLimits":{"weekly":{"usedPercent":5},"updatedAt":1700000000}}]}}}
        """#)
        XCTAssertTrue(value.usageByAccountID.isEmpty)
        XCTAssertFalse(value.warnings.isEmpty)
    }

    func testExplicitHostSystemSelectionOverridesLegacySelectionAndFallbackAccountsDoNotClaimUsage() throws {
        let explicitSystem = try parse(#"""
        {"result":{"claude":{"accounts":[{"id":"a","email":"a@example.test"}],"activeAccountId":"a","activeAccountIdsByRuntime":{"host":null}},"rateLimits":{"claudeTarget":{"runtime":"host"},"claude":{"weekly":{"usedPercent":5},"updatedAt":1700000000}}}}
        """#)
        XCTAssertNil(explicitSystem.selectedAccountID)
        XCTAssertNotNil(explicitSystem.systemUsage)
        XCTAssertTrue(explicitSystem.usageByAccountID.isEmpty)
        let fallback = try parse(#"""
        {"result":{"claude":{"accounts":[{"id":"a","email":"a@example.test","runsOnSystemDefault":true}],"activeAccountId":"a"},"rateLimits":{"claudeTarget":{"runtime":"host"},"claude":{"weekly":{"usedPercent":5},"updatedAt":1700000000}}}}
        """#)
        XCTAssertTrue(fallback.usageByAccountID.isEmpty)
        XCTAssertTrue(try XCTUnwrap(fallback.accounts.first).needsSignIn)
    }

    func testMalformedApplicableModelLimitsAreFlagged() throws {
        for modelLimit in [
            #""fableWeekly":{"usedPercent":"unknown"}"#,
            #""fableWeekly":{"usedPercent":true}"#,
            #""buckets":[{"name":"Model limit","usedPercent":"unknown"}]"#,
            #""buckets":"unknown""#
        ] {
            let value = try parse("{\"result\":{\"claude\":{\"accounts\":[{\"id\":\"a\",\"email\":\"a@example.test\"}],\"activeAccountId\":\"a\"},\"rateLimits\":{\"claudeTarget\":{\"runtime\":\"host\"},\"claude\":{\"session\":{\"usedPercent\":20},\"weekly\":{\"usedPercent\":30},\"updatedAt\":1700000000,\"status\":\"ok\",\(modelLimit)}}}}")
            let snapshot = try XCTUnwrap(value.usageByAccountID["a"])
            XCTAssertEqual(snapshot.windows.map(\.id), ["session", "weekly"])
            XCTAssertNotNil(snapshot.error)
        }
    }

    func testAbsentAndNullOptionalModelLimitsDoNotInvalidateKnownQuota() throws {
        for modelLimit in ["", #","fableWeekly":null,"buckets":null"#] {
            let value = try parse("{\"result\":{\"claude\":{\"accounts\":[{\"id\":\"a\",\"email\":\"a@example.test\"}],\"activeAccountId\":\"a\"},\"rateLimits\":{\"claudeTarget\":{\"runtime\":\"host\"},\"claude\":{\"session\":{\"usedPercent\":20},\"weekly\":{\"usedPercent\":30},\"updatedAt\":1700000000,\"status\":\"ok\"\(modelLimit)}}}}")
            let snapshot = try XCTUnwrap(value.usageByAccountID["a"])
            XCTAssertNil(snapshot.error)
        }
    }

    func testMalformedEnvelopeAndFailedResponseThrow() {
        XCTAssertThrowsError(try parse("[]"))
        XCTAssertThrowsError(try parse(#"{"ok":false,"error":{"message":"private output"}}"#))
        XCTAssertThrowsError(try parse(#"{"result":{}}"#))
    }

    func testInvalidDecodedPercentagesThrow() {
        let invalid = #"{"id":"weekly","title":"Weekly","usedPercent":101}"#
        XCTAssertThrowsError(try JSONDecoder().decode(QuotaWindow.self, from: Data(invalid.utf8)))
    }
}
