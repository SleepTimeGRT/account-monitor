import XCTest
@testable import MonitorCore

final class OrcaInstallationDiscoveryTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeApp(at directory: URL, identifier: String = "com.stablyai.orca") throws -> URL {
        let bundle = directory.appendingPathComponent("Orca.app")
        let contents = bundle.appendingPathComponent("Contents")
        let cli = contents.appendingPathComponent("Resources/bin/orca")
        let native = contents.appendingPathComponent("MacOS/Orca")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: native.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Orca"], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        for executable in [cli, native] {
            try Data("#!/bin/sh\nexit 99\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        return cli
    }

    func testDiscoversDesktopBundleWithoutPATHCLI() throws {
        let home = try temporaryDirectory()
        let applications = home.appendingPathComponent("Applications")
        let cli = try makeApp(at: applications)
        let detected = OrcaInstallationDiscovery.detect(home: home, applicationDirectories: [applications], searchDirectories: [])
        XCTAssertEqual(detected?.executable, cli.path)
        XCTAssertEqual(detected?.applicationPath, applications.appendingPathComponent("Orca.app").path)
    }

    func testRecognizesConfiguredSymlinkToDesktopCLIOutsideDefaultApplications() throws {
        let home = try temporaryDirectory()
        let cli = try makeApp(at: home.appendingPathComponent("Custom Apps"))
        let shortcut = home.appendingPathComponent("orca")
        try FileManager.default.createSymbolicLink(at: shortcut, withDestinationURL: cli)
        let detected = OrcaInstallationDiscovery.detect(preferredExecutable: shortcut.path, home: home, applicationDirectories: [], searchDirectories: [])
        XCTAssertEqual(detected?.executable, shortcut.path)
        XCTAssertEqual(detected?.applicationPath, home.appendingPathComponent("Custom Apps/Orca.app").path)
    }

    func testRejectsUnrelatedExecutableAndWrongBundleIdentityWithoutExecutingThem() throws {
        let home = try temporaryDirectory()
        let unrelated = home.appendingPathComponent("orca")
        try Data("#!/bin/sh\ntouch '\(home.appendingPathComponent("unexpected-launch").path)'\n".utf8).write(to: unrelated)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unrelated.path)
        XCTAssertNil(OrcaInstallationDiscovery.detect(preferredExecutable: unrelated.path, home: home, applicationDirectories: [], searchDirectories: []))
        let cli = try makeApp(at: home.appendingPathComponent("Applications"), identifier: "org.gnome.Orca")
        XCTAssertNil(OrcaInstallationDiscovery.detect(preferredExecutable: cli.path, home: home, applicationDirectories: [], searchDirectories: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("unexpected-launch").path))
    }

    func testMissingDesktopOrNonExecutableBundledCLIReturnsNoInstallation() throws {
        let home = try temporaryDirectory()
        XCTAssertNil(OrcaInstallationDiscovery.detect(home: home, applicationDirectories: [], searchDirectories: []))
        let applications = home.appendingPathComponent("Applications")
        let cli = try makeApp(at: applications)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cli.path)
        XCTAssertNil(OrcaInstallationDiscovery.detect(home: home, applicationDirectories: [applications], searchDirectories: []))
    }

    func testUnrelatedPreferredCLIStillDiscoversInstalledDesktop() throws {
        let home = try temporaryDirectory()
        let applications = home.appendingPathComponent("Applications")
        let cli = try makeApp(at: applications)
        let generic = home.appendingPathComponent("orca")
        try Data("#!/bin/sh\nexit 99\n".utf8).write(to: generic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: generic.path)
        let detected = OrcaInstallationDiscovery.detect(preferredExecutable: generic.path, home: home, applicationDirectories: [applications], searchDirectories: [])
        XCTAssertEqual(detected?.executable, cli.path)
    }

    func testDirectoryNamedCLICannotQualifyAsAnInstallation() throws {
        let home = try temporaryDirectory()
        let applications = home.appendingPathComponent("Applications")
        let cli = try makeApp(at: applications)
        try FileManager.default.removeItem(at: cli)
        try FileManager.default.createDirectory(at: cli, withIntermediateDirectories: false)
        XCTAssertNil(OrcaInstallationDiscovery.detect(home: home, applicationDirectories: [applications], searchDirectories: []))
    }
}
