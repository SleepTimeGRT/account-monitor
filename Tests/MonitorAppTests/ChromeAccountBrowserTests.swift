import Darwin
import Foundation
import XCTest
@testable import MonitorApp

final class ChromeAccountBrowserTests: XCTestCase {
    func testIdentityDeterminesStablePrivateProfileWithoutRawIdentifiers() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try ChromeAccountProfile(accountID: "managed:fixture-one", email: " One@Example.test ", root: root)
        let again = try ChromeAccountProfile(accountID: "managed:fixture-one", email: "one@example.test", root: root)
        let otherAccount = try ChromeAccountProfile(accountID: "managed:fixture-two", email: "one@example.test", root: root)
        let changedEmail = try ChromeAccountProfile(accountID: "managed:fixture-one", email: "two@example.test", root: root)

        XCTAssertEqual(first.directory, again.directory)
        XCTAssertNotEqual(first.directory, otherAccount.directory)
        XCTAssertNotEqual(first.directory, changedEmail.directory)
        XCTAssertFalse(first.directory.path.contains("fixture-one"))
        XCTAssertFalse(first.directory.path.contains("example.test"))
        XCTAssertEqual(first.directory.lastPathComponent.count, 64)

        try first.prepare()
        let marker = first.directory.appendingPathComponent("existing-state")
        try Data("fixture".utf8).write(to: marker)
        try again.prepare()
        XCTAssertEqual(try Data(contentsOf: marker), Data("fixture".utf8))
        let attributes = try FileManager.default.attributesOfItem(atPath: first.directory.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual(first.arguments, ["--user-data-dir=\(first.directory.path)", "--no-first-run", "--no-default-browser-check", "--new-window", "https://claude.ai/"])
    }

    func testBlankIdentityCannotCreateProfile() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try ChromeAccountProfile(accountID: " ", email: "one@example.test", root: root))
        XCTAssertThrowsError(try ChromeAccountProfile(accountID: "fixture", email: " \n", root: root))
    }

    func testSymlinkAndSharedWritableProfileAreRejected() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = try ChromeAccountProfile(accountID: "fixture", email: "one@example.test", root: root)
        let other = root.appendingPathComponent("unrelated")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: profile.directory, withDestinationURL: other)
        XCTAssertThrowsError(try profile.prepare())
        try FileManager.default.removeItem(at: profile.directory)
        try profile.prepare()
        XCTAssertEqual(chmod(profile.directory.path, 0o755), 0)
        XCTAssertThrowsError(try profile.prepare())
    }

    func testSymlinkInProfileRootIsRejected() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        let link = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)
        let profile = try ChromeAccountProfile(accountID: "fixture", email: "one@example.test",
                                               root: link.appendingPathComponent("profiles"))
        XCTAssertThrowsError(try profile.prepare())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
    }

    private func temporaryRoot() throws -> URL {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("account-monitor-chrome-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return root
    }
}
