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

    // Fabricated values in the shape Orca 1.4.297 returns. No user data.
    private static let multiProvider = #"""
    {"result":{
      "claude":{"accounts":[{"id":"c1","email":"c1@example.test","managedAuthRuntime":"host"}],"activeAccountId":null,"activeAccountIdsByRuntime":{"host":null},"systemDefaultEmail":"sys@example.test"},
      "codex":{"accounts":[{"id":"x1","email":"x1@example.test","managedHomeRuntime":"host"},{"id":"x2","email":"x2@example.test","managedHomeRuntime":"wsl"}],
               "activeAccountId":null,"activeAccountIdsByRuntime":{"host":null},"systemDefault":{"hasAuth":true,"email":"codex-sys@example.test"}},
      "rateLimits":{
        "claudeTarget":{"runtime":"host"},"codexTarget":{"runtime":"host"},"antigravityTarget":{"runtime":"host"},
        "claude":{"session":null,"weekly":{"usedPercent":100,"resetsAt":1800000000000},"updatedAt":1700000000000,"status":"ok",
                  "claudeResetGrants":{"grants":[{"id":"g1","kind":"weekly","resetsLeft":1,"endsAt":1800000500000,"clears":["seven_day"]}],"exhausted":["seven_day"]}},
        "codex":{"weekly":{"usedPercent":85,"resetsAt":1800000000000},"updatedAt":1700000000000,"status":"ok",
                 "rateLimitResetCredits":{"availableCount":2,"nextExpiresAt":1800000100000,"credits":[{"status":"available","expiresAt":1800000100000}]},
                 "usageMetadata":{"readingAccount":{"accountId":null,"runtime":"host"}}},
        "inactiveCodexAccounts":[
          {"accountId":"x1","rateLimits":{"weekly":{"usedPercent":24},"updatedAt":1700000000000,"status":"ok",
            "rateLimitResetCredits":{"availableCount":0},"usageMetadata":{"readingAccount":{"accountId":"x1","runtime":"host"}}}},
          {"accountId":"x2","rateLimits":{"weekly":{"usedPercent":1},"updatedAt":1700000000000,"status":"ok"}}],
        "antigravity":{"weekly":{"usedPercent":0,"resetsAt":1800000000000},"buckets":[{"id":"b","name":"Gemini","usedPercent":0}],"updatedAt":1700000000000,"status":"ok"},
        "antigravityAccounts":[],
        "grok":{"session":null,"weekly":null,"updatedAt":0,"status":"unavailable"}
      }}}
    """#

    func testCodexAndAntigravityReadingsAreAttributedBySlot() throws {
        let value = try parse(Self.multiProvider)
        XCTAssertEqual(value.providers.map(\.provider), [.claude, .codex, .antigravity])
        let codex = try XCTUnwrap(value.others.first { $0.provider == .codex })
        // The active reading's slot is null: it is the system login, not a managed account.
        XCTAssertEqual(codex.systemUsage?.email, "codex-sys@example.test")
        XCTAssertEqual(codex.systemUsage?.windows.first?.remainingPercent, 15)
        XCTAssertEqual(codex.systemUsage?.resetCredits, ResetCredits(availableCount: 2, nextExpiresAt: Date(timeIntervalSince1970: 1_800_000_100)))
        XCTAssertEqual(codex.usageByAccountID["x1"]?.windows.first?.remainingPercent, 76)
        XCTAssertEqual(codex.usageByAccountID["x1"]?.resetCredits?.availableCount, 0)
        // A WSL-managed home is never assigned host usage.
        XCTAssertNil(codex.usageByAccountID["x2"])
        let antigravity = try XCTUnwrap(value.others.first { $0.provider == .antigravity })
        XCTAssertTrue(antigravity.accounts.isEmpty)
        XCTAssertEqual(antigravity.systemUsage?.windows.map(\.id), ["weekly", "bucket-0"])
        XCTAssertNil(antigravity.systemUsage?.resetCredits)
    }

    func testClaudeResetGrantsAreSummedAndAbsentCreditsStayUnknown() throws {
        let value = try parse(Self.multiProvider)
        XCTAssertEqual(value.systemUsage?.resetCredits, ResetCredits(availableCount: 1, nextExpiresAt: Date(timeIntervalSince1970: 1_800_000_500)))
        XCTAssertNil(OrcaSnapshotParser.resetCredits(["weekly": ["usedPercent": 10]]))
        XCTAssertNil(OrcaSnapshotParser.resetCredits(["rateLimitResetCredits": ["availableCount": -1]]))
        XCTAssertNil(OrcaSnapshotParser.resetCredits(["rateLimitResetCredits": ["availableCount": 1.5]]))
        XCTAssertNil(OrcaSnapshotParser.resetCredits(["claudeResetGrants": ["grants": [["resetsLeft": "2"]]]]))
    }

    func testInactiveCodexReadingFromAnotherSlotIsIgnored() throws {
        let value = try parse(#"""
        {"result":{"codex":{"accounts":[{"id":"x1","email":"x1@example.test"}],"activeAccountId":"x1"},
          "rateLimits":{"codexTarget":{"runtime":"host"},
            "inactiveCodexAccounts":[{"accountId":"x1","rateLimits":{"weekly":{"usedPercent":5},"updatedAt":1700000000,"usageMetadata":{"readingAccount":{"accountId":"other","runtime":"host"}}}}]}}}
        """#)
        let codex = try XCTUnwrap(value.others.first { $0.provider == .codex })
        XCTAssertTrue(codex.usageByAccountID.isEmpty)
        XCTAssertFalse(value.warnings.isEmpty)
        XCTAssertTrue(value.accounts.isEmpty)
    }

    func testSavedAntigravityAccountsPreferTheLiveReadingForTheirLogin() throws {
        let value = try parse(#"""
        {"result":{"rateLimits":{"antigravityTarget":{"runtime":"host"},
          "antigravity":{"weekly":{"usedPercent":40},"updatedAt":1700000100,"status":"ok","usageMetadata":{"account":{"id":"a2","email":"a2@example.test"}}},
          "antigravityAccounts":[
            {"accountId":"a1","email":"a1@example.test","active":false,"rateLimits":{"weekly":{"usedPercent":10},"updatedAt":1700000000,"status":"ok"}},
            {"accountId":"a2","email":"a2@example.test","displayName":"Work","active":true,"selected":true,"rateLimits":{"weekly":{"usedPercent":20},"updatedAt":1700000000,"status":"ok"}}]}}}
        """#)
        let antigravity = try XCTUnwrap(value.others.first { $0.provider == .antigravity })
        XCTAssertEqual(antigravity.accounts.map(\.id), ["a1", "a2"])
        XCTAssertEqual(antigravity.selectedAccountID, "a2")
        XCTAssertEqual(antigravity.usageByAccountID["a1"]?.windows.first?.usedPercent, 10)
        XCTAssertEqual(antigravity.usageByAccountID["a2"]?.windows.first?.usedPercent, 40)
        XCTAssertNil(antigravity.systemUsage)
    }

    func testPlanTypeIsKeptAndLabelled() throws {
        let raw = #"{"result":{"codex":{"accounts":[],"activeAccountId":null,"systemDefault":{"email":"s@example.test"}},"rateLimits":{"codex":{"weekly":{"usedPercent":1},"updatedAt":1700000000,"status":"ok","planType":"self_serve_business_prolite"}}}}"#
        let codex = try XCTUnwrap(parse(raw).others.first)
        XCTAssertEqual(codex.systemUsage?.planType, "self_serve_business_prolite")
        XCTAssertEqual(codex.systemUsage?.planLabel(for: .codex), "Business")
        let ultra = UsageSnapshot(windows: [], observedAt: .now, source: "f", planType: "max_20x")
        XCTAssertEqual(ultra.planLabel(for: .claude), "Ultra")
        XCTAssertEqual(UsageSnapshot(windows: [], observedAt: .now, source: "f", planType: "max_5x").planLabel(for: .claude), "Max")
        XCTAssertEqual(ultra.planLabel(for: .codex), "Max 20x")
        XCTAssertEqual(UsageSnapshot(windows: [], observedAt: .now, source: "f", planType: "pro").planLabel(for: .codex), "Pro")
        XCTAssertNil(UsageSnapshot(windows: [], observedAt: .now, source: "f", planType: "unknown").planLabel(for: .codex))
        XCTAssertNil(UsageSnapshot(windows: [], observedAt: .now, source: "f").planLabel(for: .claude))
    }

    func testCompleteReadingWithoutAWindowMeansThePlanHasNoSuchLimit() throws {
        // A Claude Ultra (max_20x) reading has no five-hour window.
        let ok = try parse(#"""
        {"result":{"claude":{"accounts":[{"id":"a","email":"a@example.test"}],"activeAccountId":"a"},"rateLimits":{"claudeTarget":{"runtime":"host"},
          "claude":{"session":null,"weekly":{"usedPercent":21},"fableWeekly":{"usedPercent":0},"updatedAt":1700000000,"status":"ok","error":null,"planType":"max_20x"}}}}
        """#)
        let usage = try XCTUnwrap(ok.usageByAccountID["a"])
        XCTAssertEqual(usage.absentWindowIDs, ["session", "monthly"])
        // A failed, empty or untimed reading never turns a missing window into "no limit".
        for bad in [#""session":null,"weekly":{"usedPercent":21},"updatedAt":1700000000,"status":"error","error":"expired""#,
                    #""session":null,"weekly":null,"updatedAt":1700000000,"status":"ok""#,
                    #""session":null,"weekly":{"usedPercent":21},"status":"ok""#] {
            let value = try parse("{\"result\":{\"claude\":{\"accounts\":[{\"id\":\"a\",\"email\":\"a@example.test\"}],\"activeAccountId\":\"a\"},\"rateLimits\":{\"claudeTarget\":{\"runtime\":\"host\"},\"claude\":{\(bad)}}}}")
            XCTAssertEqual(value.usageByAccountID["a"]?.absentWindowIDs, [], bad)
        }
    }

    func testSystemDefaultLoginStaysVisibleWhileAManagedAccountIsSelected() throws {
        // Same email, two Claude accounts: managed Ultra selected, System default Team kept under Orca's fixed key.
        let value = try parse(#"""
        {"result":{
          "claude":{"accounts":[{"id":"m1","email":"same@example.test","managedAuthRuntime":"host"}],"activeAccountIdsByRuntime":{"host":"m1"},"systemDefaultEmail":"same@example.test"},
          "codex":{"accounts":[{"id":"x1","email":"x@example.test","managedHomeRuntime":"host"}],"activeAccountIdsByRuntime":{"host":"x1"},"systemDefault":{"email":"codex-sys@example.test"}},
          "rateLimits":{"claudeTarget":{"runtime":"host"},"codexTarget":{"runtime":"host"},
            "claude":{"weekly":{"usedPercent":21},"updatedAt":1700000000,"status":"ok","planType":"max_20x","usageMetadata":{"readingAccount":{"accountId":"m1","runtime":"host"}}},
            "inactiveClaudeAccounts":[{"accountId":"claude-system-default","rateLimits":{"session":{"usedPercent":3},"weekly":{"usedPercent":0},"updatedAt":1700000000,"status":"ok","planType":"team",
              "usageMetadata":{"readingAccount":{"accountId":null,"runtime":"host"}}}}],
            "codex":{"weekly":{"usedPercent":5},"updatedAt":1700000000,"status":"ok","usageMetadata":{"readingAccount":{"accountId":"x1","runtime":"host"}}},
            "inactiveCodexAccounts":[{"accountId":"codex-system-default","rateLimits":{"weekly":{"usedPercent":50},"updatedAt":1700000000,"status":"ok",
              "usageMetadata":{"readingAccount":{"accountId":null,"runtime":"host"}}}}]}}}
        """#)
        XCTAssertEqual(value.selectedAccountID, "m1")
        XCTAssertEqual(value.usageByAccountID["m1"]?.planType, "max_20x")
        XCTAssertEqual(value.systemUsage?.planType, "team")
        XCTAssertEqual(value.systemUsage?.email, "same@example.test")
        XCTAssertTrue(value.warnings.isEmpty, "\(value.warnings)")
        let codex = try XCTUnwrap(value.others.first { $0.provider == .codex })
        XCTAssertEqual(codex.systemUsage?.email, "codex-sys@example.test")
        XCTAssertEqual(codex.usageByAccountID["x1"]?.windows.first?.usedPercent, 5)
    }

    func testSystemDefaultKeyWithAManagedReadingSlotIsIgnored() throws {
        let value = try parse(#"""
        {"result":{"claude":{"accounts":[{"id":"m1","email":"a@example.test"}],"activeAccountIdsByRuntime":{"host":"m1"},"systemDefaultEmail":"s@example.test"},
          "rateLimits":{"claudeTarget":{"runtime":"host"},"inactiveClaudeAccounts":[{"accountId":"claude-system-default","rateLimits":{"weekly":{"usedPercent":1},"updatedAt":1700000000,"status":"ok",
            "usageMetadata":{"readingAccount":{"accountId":"m1","runtime":"host"}}}}]}}}
        """#)
        XCTAssertNil(value.systemUsage)
    }

    func testResponseWithoutAnyProviderIsRejected() {
        XCTAssertThrowsError(try parse(#"{"result":{"unrelated":true}}"#))
    }
}
