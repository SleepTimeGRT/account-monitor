import Darwin
import Foundation
import XCTest
@testable import MonitorCore

final class ClaudeCLIUsageTests: XCTestCase, @unchecked Sendable {
    func testParsesRepaintedScreenAndKeepsUnknownQuotaUnknown() throws {
        let screen = "Current session\r\n99% used\r\n\u{1B}[1A\u{1B}[2K\r24% used\r\nCurrent week (all models)\r\n60% used\r\nResets in 2d 3h\r\nCurrent week (Fable)\r\nnot available\r\n"
        let usage = try UsageParser.parse(screen)
        XCTAssertEqual(usage.windows.map(\.id), ["session", "weekly"])
        XCTAssertEqual(usage.windows.map(\.usedPercent), [24, 60])
        XCTAssertNotNil(usage.error)
        XCTAssertEqual(usage.windows.last?.resetDescription, "Resets in 2d 3h")
    }

    func testSafePTYUsesAccountConfigAndChecksIdentityAfterUsage() async throws {
        let fixture = try makeFixture(identityChanges: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let result = try await ClaudeCLIUsage.read(executable: fixture.executable, configDirectory: fixture.config,
                                                  expectedEmail: "member@example.test", workspace: fixture.workspace)
        XCTAssertEqual(result.windows.map(\.usedPercent), [24, 60])
        XCTAssertEqual(result.email, "member@example.test")
        XCTAssertEqual(try String(contentsOf: fixture.root.appendingPathComponent("auth-count"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "2")
    }

    func testIdentityChangeDiscardsUsage() async throws {
        let fixture = try makeFixture(identityChanges: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        do {
            _ = try await ClaudeCLIUsage.read(executable: fixture.executable, configDirectory: fixture.config,
                                             expectedEmail: "member@example.test", workspace: fixture.workspace)
            XCTFail("An observation from a changed account must be discarded")
        } catch {
            XCTAssertEqual(error as? ClaudeCLIUsageError, .identityMismatch)
        }
    }

    func testTrustPromptCanReuseAnExistingLegacyWorkspace() async throws {
        let fixture = try makeFixture(identityChanges: false, currentWorkspaceNeedsTrust: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let legacy = fixture.root.appendingPathComponent("legacy")
        do {
            _ = try await ClaudeCLIUsage.read(executable: fixture.executable, configDirectory: fixture.config,
                                              expectedEmail: "member@example.test", workspace: fixture.workspace,
                                              legacyWorkspace: legacy)
            XCTFail("An absent legacy workspace cannot satisfy the trust prompt")
        } catch {
            XCTAssertEqual(error as? ClaudeCLIUsageError, .setupRequired)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))

        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let usage = try await ClaudeCLIUsage.read(executable: fixture.executable, configDirectory: fixture.config,
                                                 expectedEmail: "member@example.test", workspace: fixture.workspace,
                                                 legacyWorkspace: legacy)
        XCTAssertEqual(usage.windows.map(\.usedPercent), [24, 60])
    }

    func testSameEmailOrganizationChangeDiscardsUsage() async throws {
        let fixture = try makeFixture(identityChanges: false, organizationChanges: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        do {
            _ = try await ClaudeCLIUsage.read(executable: fixture.executable, configDirectory: fixture.config,
                                             expectedEmail: "member@example.test", workspace: fixture.workspace)
            XCTFail("An observation from another organization must be discarded")
        } catch {
            XCTAssertEqual(error as? ClaudeCLIUsageError, .identityMismatch)
        }
    }

    func testEnvironmentDropsProviderAndBrowserOverrides() {
        let result = ClaudeCLIUsage.environment(configDirectory: URL(fileURLWithPath: "/fixture/account"), inherited: [
            "HOME": "/fixture", "ANTHROPIC_API_KEY": "fixture", "CLAUDE_CONFIG_DIR": "/wrong",
            "CLAUDE_CODE_USE_BEDROCK": "1", "BROWSER": "fixture", "CLAUDECODE": "1"
        ])
        XCTAssertNil(result["ANTHROPIC_API_KEY"])
        XCTAssertNil(result["CLAUDE_CODE_USE_BEDROCK"])
        XCTAssertNil(result["BROWSER"])
        XCTAssertEqual(result["CLAUDE_CONFIG_DIR"], "/fixture/account")
        XCTAssertEqual(result["CLAUDECODE"], "1")
    }

    func testTrustAndLoginScreensRequireHumanSetup() {
        for text in ["Do you trust the files in this folder?", "Please log in"] {
            XCTAssertTrue(UsageParser.blocked(text))
            XCTAssertThrowsError(try UsageParser.parse(text))
        }
    }

    func testCancellationStopsOnlyTheOwnedProcessGroup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cli-usage-cancel-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let child = try CLIUsageCommand(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["20"],
                                        environment: [:], directory: root, terminal: false)
        let task = Task { try await child.collect(timeout: 10) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled collection must stop") }
        catch is CancellationError { }
        XCTAssertTrue(child.isCancelled)
        XCTAssertNotNil(child.poll())
    }

    private func makeFixture(identityChanges: Bool, organizationChanges: Bool = false,
                             currentWorkspaceNeedsTrust: Bool = false) throws -> (root: URL, executable: URL, config: URL, workspace: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cli-usage-fixture-\(UUID())")
        let config = root.appendingPathComponent("config")
        let workspace = root.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let executable = root.appendingPathComponent("claude")
        let script = """
        #!/bin/sh
        [ "$CLAUDE_CONFIG_DIR" = '\(config.path)' ] || exit 11
        if [ "$1 $2" = 'auth status' ]; then
          count=0
          [ ! -f '\(root.path)/auth-count' ] || count=$(cat '\(root.path)/auth-count')
          count=$((count + 1))
          printf '%s' "$count" > '\(root.path)/auth-count'
          email=member@example.test
          if [ '\(identityChanges)' = true ] && [ "$count" = 2 ]; then email=other@example.test; fi
          org=fixture-organization
          if [ '\(organizationChanges)' = true ] && [ "$count" = 2 ]; then org=other-organization; fi
          printf '{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","email":"%s","orgId":"%s"}' "$email" "$org"
          exit
        fi
        if [ "$1" = --help ]; then printf '%s' '--safe-mode --strict-mcp-config --mcp-config --no-chrome --tools'; exit; fi
        test -t 0 && test -t 1 || exit 12
        [ "$#" = 9 ] && [ "$1" = --safe-mode ] && [ "$2" = --strict-mcp-config ] && [ "$3" = --mcp-config ] && [ "$4" = '{"mcpServers":{}}' ] && [ "$5" = --no-chrome ] && [ "$6" = --tools ] && [ -z "$7" ] && [ "$8" = -- ] && [ "$9" = /usage ] || exit 13
        if [ '\(currentWorkspaceNeedsTrust)' = true ] && [ "$(basename "$(pwd)")" = workspace ]; then
          printf '%s\\r\\n' 'Do you trust the files in this folder?'
          sleep 20
          exit 14
        fi
        printf 'Current session\\r\\n24%% used\\r\\nCurrent week (all models)\\r\\n60%% used\\r\\n'
        sleep 20
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        chmod(executable.path, 0o700)
        return (root, executable, config, workspace)
    }
}
