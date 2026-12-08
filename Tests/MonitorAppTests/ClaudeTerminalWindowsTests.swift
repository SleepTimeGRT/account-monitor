import AppKit
import Foundation
import XCTest
@testable import MonitorApp

final class ClaudeTerminalConfigurationTests: XCTestCase {
    func testChildEnvironmentScopesAuthenticationAndDropsProviderOverrides() throws {
        let config = URL(fileURLWithPath: "/private/tmp/fixture-account", isDirectory: true)
        let environment = ClaudeTerminalConfiguration.environment(
            configDirectory: config,
            inherited: [
                "HOME": "/private/tmp/fixture-home",
                "USER": "fixture",
                "LANG": "ko_KR.UTF-8",
                "ANTHROPIC_API_KEY": "fixture-key",
                "ANTHROPIC_BASE_URL": "https://example.test",
                "CLAUDE_CODE_OAUTH_TOKEN": "fixture-oauth",
                "CLAUDE_CONFIG_DIR": "/private/tmp/other-account",
                "CLAUDE_CODE_USE_BEDROCK": "1",
                "BROWSER": "/private/tmp/browser-wrapper",
                "NODE_OPTIONS": "--require /private/tmp/injected.js"
            ]
        )

        XCTAssertEqual(environment["CLAUDE_CONFIG_DIR"], config.path)
        XCTAssertEqual(environment["HOME"], "/private/tmp/fixture-home")
        XCTAssertEqual(environment["LANG"], "ko_KR.UTF-8")
        for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN",
                    "CLAUDE_CODE_USE_BEDROCK", "BROWSER", "NODE_OPTIONS"] {
            XCTAssertNil(environment[key], key)
        }
        XCTAssertEqual(environment["TERM"], "xterm-256color")
    }

    func testSystemIdentityMatchesOnlyDirectClaudeSubscription() {
        let expected = "one@example.test"
        let accepted = Data(#"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","email":" One@Example.test "}"#.utf8)
        XCTAssertTrue(ClaudeTerminalConfiguration.matchesSystemIdentity(accepted, expectedEmail: expected))
        for json in [
            #"{"loggedIn":false,"authMethod":"claude.ai","email":"one@example.test"}"#,
            #"{"loggedIn":true,"authMethod":"api_key","email":"one@example.test"}"#,
            #"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"bedrock","email":"one@example.test"}"#,
            #"{"loggedIn":true,"authMethod":"claude.ai","email":"two@example.test"}"#,
            #"{"loggedIn":true,"authMethod":"claude.ai","email":""}"#,
            #"{}"#
        ] {
            XCTAssertFalse(ClaudeTerminalConfiguration.matchesSystemIdentity(Data(json.utf8), expectedEmail: expected))
        }
        XCTAssertFalse(ClaudeTerminalConfiguration.matchesSystemIdentity(accepted, expectedEmail: " "))
    }

    func testExecutableDiscoveryRejectsShellWrapper() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let wrapper = root.appendingPathComponent("claude")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: wrapper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)

        XCTAssertThrowsError(try ClaudeTerminalConfiguration.executable(candidates: [wrapper]))
        XCTAssertEqual(try ClaudeTerminalConfiguration.executable(candidates: [URL(fileURLWithPath: "/usr/bin/true")]).path,
                       "/usr/bin/true")
    }
}

import SwiftTerm

@MainActor
final class ClaudeTerminalPTYTests: XCTestCase {
    func testPseudoTerminalChildReceivesOnlySelectedAccountConfiguration() async {
        let output = expectation(description: "Scoped environment reached PTY child")
        let delegate = TerminalFixtureDelegate(expectation: output)
        let process = LocalProcess(delegate: delegate, dispatchQueue: .main)
        let scoped = ClaudeTerminalConfiguration.environment(
            configDirectory: URL(fileURLWithPath: "/private/tmp/fixture-selected-account"),
            inherited: ["HOME": "/private/tmp/fixture-home", "ANTHROPIC_API_KEY": "fixture-secret",
                        "CLAUDE_CONFIG_DIR": "/private/tmp/fixture-other-account"]
        )
        process.startProcess(executable: "/usr/bin/env", args: [],
                             environment: scoped.map { "\($0.key)=\($0.value)" },
                             currentDirectory: "/private/tmp")
        await fulfillment(of: [output], timeout: 5)
        if process.running { process.terminate() }

        XCTAssertTrue(delegate.output.contains("CLAUDE_CONFIG_DIR=/private/tmp/fixture-selected-account"))
        XCTAssertFalse(delegate.output.contains("fixture-other-account"))
        XCTAssertFalse(delegate.output.contains("fixture-secret"))
        XCTAssertFalse(delegate.output.contains("ANTHROPIC_API_KEY"))
    }
}

@MainActor
private final class TerminalFixtureDelegate: @preconcurrency LocalProcessDelegate {
    private let expectation: XCTestExpectation
    private(set) var output = ""
    private var fulfilled = false

    init(expectation: XCTestExpectation) { self.expectation = expectation }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {}

    func dataReceived(slice: ArraySlice<UInt8>) {
        output += String(decoding: slice, as: UTF8.self)
        if !fulfilled && output.contains("CLAUDE_CONFIG_DIR=/private/tmp/fixture-selected-account") {
            fulfilled = true
            expectation.fulfill()
        }
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
    }
}
