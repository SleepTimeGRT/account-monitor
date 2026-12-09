import XCTest
import Darwin
@testable import MonitorCore

final class OrcaLocalRPCClientTests: XCTestCase, @unchecked Sendable {
    func testCachedReadNeverRequestsProviderRefreshAndPreservesQuotaAge() async throws {
        let f = try RPCFixture(); defer { f.clean() }
        try f.serve { request in
            XCTAssertEqual(request["authToken"] as? String, RPCFixture.token)
            XCTAssertEqual(request["method"] as? String, "accounts.list")
            let params = request["params"] as? [String: Any]
            XCTAssertEqual(Set(params?.keys.map { $0 } ?? []), ["refreshUsage", "refreshStaleUsage"])
            XCTAssertEqual(params?["refreshUsage"] as? Bool, false)
            XCTAssertEqual(params?["refreshStaleUsage"] as? Bool, false)
            return f.response(request, result: Self.cachedResult)
        }
        let snapshot = try await f.client.readCachedSnapshot()
        XCTAssertEqual(snapshot.accounts.map(\.id), ["account-1"])
        XCTAssertEqual(snapshot.usageByAccountID["account-1"]?.observedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(snapshot.usageByAccountID["account-1"]?.windows.first?.usedPercent, 25)
        XCTAssertEqual(f.statusRequestCount, 1)
    }

    func testExplicitRefreshRequestsOnlyClaudeProvider() async throws {
        let f = try RPCFixture(); defer { f.clean() }
        try f.writeBuild(version: "1.4.1000", commit: String(repeating: "a", count: 40), daemon: 130)
        f.statusVersion = "1.4.1000"
        try f.serve { request in
            XCTAssertEqual(request["method"] as? String, "accounts.list")
            let params = request["params"] as? [String: Any]
            XCTAssertEqual(Set(params?.keys.map { $0 } ?? []), ["refreshUsage", "refreshStaleUsage", "refreshProvider"])
            XCTAssertEqual(params?["refreshUsage"] as? Bool, false)
            XCTAssertEqual(params?["refreshStaleUsage"] as? Bool, false)
            XCTAssertEqual(params?["refreshProvider"] as? String, "claude")
            return f.response(request, result: Self.cachedResult)
        }
        let snapshot = try await f.client.refreshClaudeSnapshot()
        XCTAssertEqual(snapshot.accounts.count, 1)
        XCTAssertEqual(f.statusRequestCount, 1)
    }

    func testUnknownCompatibleBuildReadsCacheWithoutRefreshing() async throws {
        let f = try RPCFixture(); defer { f.clean() }
        try f.writeBuild(version: "1.5.0-beta.1", commit: String(repeating: "b", count: 40), daemon: 130)
        f.statusVersion = "1.5.0-beta.1"
        try f.serve { request in
            XCTAssertEqual(request["method"] as? String, "accounts.list")
            let params = request["params"] as? [String: Bool]
            XCTAssertEqual(params, ["refreshUsage": false, "refreshStaleUsage": false])
            return f.response(request, result: Self.cachedResult)
        }
        let snapshot = try await f.client.readCachedSnapshot()
        XCTAssertEqual(snapshot.accounts.map(\.id), ["account-1"])
        XCTAssertEqual(f.statusRequestCount, 1)
    }

    func testOlderBuildCanIgnoreProviderRefreshAndReturnItsCache() async throws {
        let f = try RPCFixture(); defer { f.clean() }
        try f.serve { request in
            XCTAssertEqual(request["method"] as? String, "accounts.list")
            let params = request["params"] as? [String: Any]
            // Older Orca schemas strip refreshProvider and use these flags.
            XCTAssertEqual(params?["refreshUsage"] as? Bool, false)
            XCTAssertEqual(params?["refreshStaleUsage"] as? Bool, false)
            return f.response(request, result: Self.cachedResult)
        }
        let snapshot = try await f.client.refreshClaudeSnapshot()
        XCTAssertEqual(snapshot.usageByAccountID["account-1"]?.observedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(f.statusRequestCount, 1)
    }

    func testUnauditedBuildIsAcceptedOptimisticallyForEveryProvider() async throws {
        for provider in UsageProvider.allCases {
            let f = try RPCFixture(); defer { f.clean() }
            try f.writeBuild(version: "9.9.999", commit: String(repeating: "c", count: 40), daemon: 999)
            f.statusVersion = "9.9.999"
            f.statusProtocol = 4
            try f.serve { request in
                let params = request["params"] as? [String: Any]
                XCTAssertEqual(params?["refreshProvider"] as? String, provider.rawValue)
                XCTAssertEqual(params?["refreshUsage"] as? Bool, false)
                XCTAssertEqual(params?["refreshStaleUsage"] as? Bool, false)
                return f.response(request, result: Self.cachedResult)
            }
            let snapshot = try await f.client.refreshSnapshot(provider: provider)
            XCTAssertEqual(snapshot.accounts.count, 1)
            XCTAssertEqual(f.statusRequestCount, 1)
        }
    }

    func testBuildIdentityMismatchIsStillRejectedBeforeAccountRequest() async throws {
        for mode in ["appId", "platform", "format", "commit"] {
            let f = try RPCFixture(); defer { f.clean() }
            switch mode {
            case "appId": try f.writeBuild(appId: "com.example.impostor")
            case "platform": try f.writeBuild(platform: "linux")
            case "format": try f.writeBuild(formatVersion: 2)
            default: try f.writeBuild(commit: "not-a-commit")
            }
            try f.serve { request in
                XCTFail("an unidentified build must not receive an account request")
                return f.response(request, result: Self.cachedResult)
            }
            do { _ = try await f.client.refreshClaudeSnapshot(); XCTFail("accepted \(mode)") }
            catch { XCTAssertEqual(error as? OrcaRPCError, .validation) }
            XCTAssertEqual(f.statusRequestCount, 0)
        }
    }

    func testReadUsesTheSameDiscoverySnapshotAfterStatus() async throws {
        let f = try RPCFixture(); defer { f.clean() }
        f.afterStatus = {
            try! f.writeJSON(["runtimeId": f.runtime, "pid": getpid(), "authToken": "replacement-fixture-token", "startedAt": Date().timeIntervalSince1970 * 1000, "transports": [["kind": "unix", "endpoint": f.endpoint.path]]], to: f.metadata)
        }
        try f.serve { request in
            XCTAssertEqual(request["method"] as? String, "accounts.list")
            XCTAssertEqual(request["authToken"] as? String, RPCFixture.token)
            return f.response(request, result: Self.cachedResult)
        }
        _ = try await f.client.readCachedSnapshot()
    }

    func testVerifiedClaudeDirectoryUsesPassiveReadAndMatchingManagedMarker() async throws {
        let f = try RPCFixture(); defer { f.clean() }
        let directory = try f.createClaudeProfile()
        try f.serve { request in
            XCTAssertEqual(request["method"] as? String, "accounts.list")
            let params = request["params"] as? [String: Any]
            XCTAssertEqual(Set(params?.keys.map { $0 } ?? []), ["refreshUsage", "refreshStaleUsage"])
            XCTAssertEqual(params?["refreshUsage"] as? Bool, false)
            XCTAssertEqual(params?["refreshStaleUsage"] as? Bool, false)
            return f.response(request, result: Self.cachedResult)
        }

        let actual = try await f.client.verifiedClaudeConfigDirectory(accountID: "account-1", expectedEmail: " ONE@EXAMPLE.INVALID ")
        XCTAssertEqual(actual, directory)
    }

    func testLocalClaudeDirectoryCanBeVerifiedWithoutRunningOrca() throws {
        let f = try RPCFixture(); defer { f.clean() }
        let directory = try f.createClaudeProfile()
        try FileManager.default.removeItem(at: f.metadata)
        try FileManager.default.removeItem(at: f.buildManifest)
        try FileManager.default.removeItem(at: f.executable)

        XCTAssertEqual(try f.client.verifiedLocalClaudeConfigDirectory(accountID: "account-1"), directory)
        XCTAssertEqual(f.statusRequestCount, 0)
    }

    func testLocalClaudeDirectoryRejectsInvalidIDsAndUnsafeProfiles() throws {
        let f = try RPCFixture(); defer { f.clean() }
        _ = try f.createClaudeProfile()
        for id in ["", "system", "../account-1", "account/one", "account 1", String(repeating: "a", count: 257)] {
            XCTAssertThrowsError(try f.client.verifiedLocalClaudeConfigDirectory(accountID: id)) { error in
                XCTAssertEqual(error as? OrcaRPCError, .validation)
            }
        }

        for mode in ["account", "version", "runtime", "distro", "markerMode", "homeMode", "markerLink", "homeLink"] {
            let fixture = try RPCFixture(); defer { fixture.clean() }
            let home = try fixture.createClaudeProfile()
            let marker = home.deletingLastPathComponent().appendingPathComponent("profile.json")
            var object: [String: Any] = ["version": 1, "accountId": "account-1", "runtime": "host"]
            switch mode {
            case "account": object["accountId"] = "another-account"
            case "version": object["version"] = 2
            case "runtime": object["runtime"] = "wsl"
            case "distro": object["distro"] = "fixture-distro"
            case "markerMode": chmod(marker.path, 0o644)
            case "homeMode": chmod(home.path, 0o777)
            case "markerLink":
                let target = fixture.root.appendingPathComponent("marker-target.json")
                try FileManager.default.moveItem(at: marker, to: target)
                try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: target)
            case "homeLink":
                try FileManager.default.removeItem(at: home)
                try FileManager.default.createSymbolicLink(at: home, withDestinationURL: fixture.root)
            default: XCTFail("unknown fixture")
            }
            if ["account", "version", "runtime", "distro"].contains(mode) {
                try fixture.writeJSON(object, to: marker)
            }
            XCTAssertThrowsError(try fixture.client.verifiedLocalClaudeConfigDirectory(accountID: "account-1"), mode) { error in
                XCTAssertEqual(error as? OrcaRPCError, .validation)
            }
        }
    }

    func testVerifiedClaudeDirectoryRejectsIdentityAndOwnershipDrift() async throws {
        for mode in ["email", "duplicate", "remote", "system", "missingMarker", "wrongMarker", "symlink"] {
            let f = try RPCFixture(); defer { f.clean() }
            let home = try f.createClaudeProfile()
            let marker = home.deletingLastPathComponent().appendingPathComponent("profile.json")
            if mode == "missingMarker" { try FileManager.default.removeItem(at: marker) }
            if mode == "wrongMarker" {
                try f.writeJSON(["version": 1, "accountId": "other-account", "runtime": "host"], to: marker)
            }
            if mode == "symlink" {
                try FileManager.default.removeItem(at: home)
                try FileManager.default.createSymbolicLink(at: home, withDestinationURL: f.root)
            }
            try f.serve { request in
                var roster: [[String: Any]] = [["id": "account-1", "email": "one@example.invalid", "managedAuthRuntime": "host"]]
                if mode == "duplicate" { roster.append(roster[0]) }
                if mode == "remote" { roster[0]["managedAuthRuntime"] = "wsl" }
                if mode == "system" { roster[0]["runsOnSystemDefault"] = true }
                return f.response(request, result: ["claude": ["accounts": roster]])
            }

            do {
                _ = try await f.client.verifiedClaudeConfigDirectory(
                    accountID: "account-1", expectedEmail: mode == "email" ? "other@example.invalid" : "one@example.invalid")
                XCTFail("accepted \(mode)")
            } catch { XCTAssertEqual(error as? OrcaRPCError, .validation) }
        }
    }

    func testVerifiedClaudeDirectoryRejectsInvalidInputsBeforeRPC() async throws {
        let f = try RPCFixture(); defer { f.clean() }
        for id in ["", "../account-1", "account/one", "system", "account 1"] {
            do {
                _ = try await f.client.verifiedClaudeConfigDirectory(accountID: id, expectedEmail: "one@example.invalid")
                XCTFail("accepted invalid account ID")
            } catch { XCTAssertEqual(error as? OrcaRPCError, .validation) }
        }
        do {
            _ = try await f.client.verifiedClaudeConfigDirectory(accountID: "account-1", expectedEmail: " ")
            XCTFail("accepted empty identity")
        } catch { XCTAssertEqual(error as? OrcaRPCError, .validation) }
        XCTAssertEqual(f.statusRequestCount, 0)
    }

    private static var cachedResult: [String: Any] {
        ["claude": ["accounts": [["id": "account-1", "email": "one@example.invalid", "managedAuthRuntime": "host"]], "activeAccountId": "account-1"],
         "rateLimits": ["claudeTarget": ["runtime": "host"], "claude": ["session": ["usedPercent": 25], "updatedAt": 1_700_000_000, "status": "ok"]]]
    }

    func testPublicInitializerRejectsBuildPairedWithDifferentRuntimeExecutable() async throws {
        let f = try RPCFixture(); defer { f.clean() }
        try f.serve { f.response($0, result: ["claude": ["accounts": []]]) }
        let client = OrcaLocalRPCClient(orcaExecutable: f.executable, userDataDirectory: f.root)
        do { _ = try await client.readCachedSnapshot(); XCTFail("accepted unrelated process executable") }
        catch { XCTAssertEqual(error as? OrcaRPCError, .validation) }
    }


    func testRejectsWrongIDRuntimeMalformedOversizeAndTimeoutWithoutSecrets() async throws {
        for mode in ["id", "runtime", "malformed", "oversize", "timeout", "error"] {
            let f = try RPCFixture(); defer { f.clean() }
            try f.serve { request in
                switch mode {
                case "id": return f.response(["id": "wrong"], result: [:])
                case "runtime": return f.response(request, result: [:], runtime: "different")
                case "malformed": return Data("not-json-\(RPCFixture.token)\n".utf8)
                case "oversize": return Data(repeating: 65, count: 1_048_577)
                case "timeout": Thread.sleep(forTimeInterval: 2); return Data()
                default: return try! JSONSerialization.data(withJSONObject: ["id": request["id"]!, "ok": false, "error": ["code": RPCFixture.token, "message": RPCFixture.token]]) + Data([10])
                }
            }
            let started = ContinuousClock.now
            do { _ = try await f.client.readCachedSnapshot(); XCTFail("accepted \(mode)") }
            catch let error as OrcaRPCError {
                XCTAssertEqual(error, mode == "error" ? .remote : .transport)
                if mode == "timeout" { XCTAssertLessThan(started.duration(to: .now), .milliseconds(800)) }
                XCTAssertFalse(String(describing: error).contains(RPCFixture.token))
                XCTAssertFalse(error.localizedDescription.contains(RPCFixture.token))
            }
        }
    }


    func testRejectsUnsupportedBuildStalePIDUnsafePermissionsLinksAndEndpoint() async throws {
        for mode in ["build", "pid", "metadataMode", "directoryMode", "metadataLink", "rootLink", "socketMode", "endpoint"] {
            let f = try RPCFixture(); defer { f.clean() }
            try f.serve { f.response($0, result: [:]) }
            switch mode {
            case "build": try f.writeBuild(appId: "com.example.impostor")
            case "pid": try f.writeMetadata(pid: 2_000_000_000)
            case "metadataMode": chmod(f.metadata.path, 0o644)
            case "directoryMode": chmod(f.root.path, 0o777)
            case "metadataLink": try FileManager.default.moveItem(at: f.metadata, to: f.root.appendingPathComponent("elsewhere")); try FileManager.default.createSymbolicLink(atPath: f.metadata.path, withDestinationPath: f.root.appendingPathComponent("elsewhere").path)
            case "rootLink": let link = f.root.appendingPathComponent("linked"); try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: f.root.path); f.dataRootOverride = link
            case "socketMode": chmod(f.endpoint.path, 0o666)
            case "endpoint": try f.writeMetadata(endpoint: f.root.appendingPathComponent("other.sock").path)
            default: XCTFail("unhandled fixture")
            }
            do { _ = try await f.client.readCachedSnapshot(); XCTFail("accepted \(mode)") } catch { XCTAssertTrue(error is OrcaRPCError) }
        }
    }


    func testOnlyStandardRootOwnedAdminApplicationsAncestorAllowsGroupWrite() {
        let directory = mode_t(S_IFDIR)
        XCTAssertTrue(OrcaLocalRPCClient.isTrustedDirectoryAncestor(path: "/Applications", owner: 0, group: 80, mode: directory | 0o775))
        for candidate in [
            ("/Applications", uid_t(0), gid_t(81), mode_t(0o775)),
            ("/Applications", uid_t(501), gid_t(80), mode_t(0o775)),
            ("/Applications", uid_t(0), gid_t(80), mode_t(0o777)),
            ("/Applications", uid_t(0), gid_t(80), mode_t(0o1775)),
            ("/Applications/Other", uid_t(0), gid_t(80), mode_t(0o775)),
            ("/OtherApplications", uid_t(0), gid_t(80), mode_t(0o775)),
            ("/Users/Shared", uid_t(0), gid_t(80), mode_t(0o775))
        ] {
            XCTAssertFalse(OrcaLocalRPCClient.isTrustedDirectoryAncestor(path: candidate.0, owner: candidate.1, group: candidate.2, mode: directory | candidate.3))
        }
        XCTAssertFalse(OrcaLocalRPCClient.isTrustedDirectoryAncestor(path: "/Applications", owner: 0, group: 80, mode: mode_t(S_IFLNK) | 0o775))
    }


    func testProtectedStateAndSocketOwnershipPolicyRejectsForeignUser() {
        XCTAssertTrue(OrcaLocalRPCClient.isTrustedOwner(geteuid(), allowRoot: false))
        XCTAssertFalse(OrcaLocalRPCClient.isTrustedOwner(geteuid() + 1, allowRoot: false))
        XCTAssertTrue(OrcaLocalRPCClient.isTrustedOwner(0, allowRoot: true))
        if geteuid() != 0 { XCTAssertFalse(OrcaLocalRPCClient.isTrustedOwner(0, allowRoot: false)) }
    }


    func testRejectsLiveButMismatchedSocketPeerPID() async throws {
        let f = try RPCFixture(endpointPID: getppid()); defer { f.clean() }
        f.runtimeExecutableOverride = URL(fileURLWithPath: try OrcaLocalSocket.processExecutable(pid: getppid()))
        try f.serve { f.response($0, result: ["claude": ["accounts": []]]) }
        do { _ = try await f.client.readCachedSnapshot(); XCTFail("accepted a different process") }
        catch { XCTAssertEqual(error as? OrcaRPCError, .validation) }
    }


    func testRejectsReplacedBundleNewerThanRunningProcessBeforeRead() async throws {
        let f = try RPCFixture(); defer { f.clean() }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: f.buildManifest.path)
        try f.serve { request in
            XCTFail("a replaced bundle must be rejected before any account request")
            return f.response(request, result: [:])
        }
        do { _ = try await f.client.readCachedSnapshot(); XCTFail("accepted replaced running build") }
        catch { XCTAssertEqual(error as? OrcaRPCError, .validation) }
    }


    func testRejectsAuthenticatedRuntimeVersionOrProtocolDriftBeforeRead() async throws {
        for mode in ["version", "protocol"] {
            let f = try RPCFixture(); defer { f.clean() }
            try f.writeBuild(version: "1.5.0")
            f.statusVersion = mode == "version" ? "1.5.1" : "1.5.0"
            f.statusProtocol = mode == "protocol" ? 2 : 3  // newer protocols are accepted optimistically
            try f.serve { request in
                XCTFail("unsupported runtime must not receive an account read")
                return f.response(request, result: [:])
            }
            do { _ = try await f.client.readCachedSnapshot(); XCTFail("accepted incompatible runtime") }
            catch { XCTAssertEqual(error as? OrcaRPCError, .validation) }
            XCTAssertEqual(f.statusRequestCount, 1)
        }
    }

}

private final class RPCFixture: @unchecked Sendable {
    static let token = "fixture-owner-token-never-displayed"
    let root: URL
    let executable: URL
    let metadata: URL
    let endpoint: URL
    let runtime = "abcd-fixture-runtime"
    var dataRootOverride: URL?
    var runtimeExecutableOverride: URL?
    var statusVersion = "1.4.229"
    var statusProtocol = 3
    var statusRequestCount = 0
    var afterStatus: (@Sendable () -> Void)?
    var buildManifest: URL { root.appendingPathComponent("Orca.app/Contents/Resources/orca-local-build.json") }
    var listener: Int32 = -1
    var client: OrcaLocalRPCClient { OrcaLocalRPCClient(orcaExecutable: executable, userDataDirectory: dataRootOverride ?? root, socketDirectory: root, timeout: 0.12, fixtureRuntimeExecutable: runtimeExecutableOverride ?? URL(fileURLWithPath: try! OrcaLocalSocket.processExecutable(pid: getpid()))) }
    init(endpointPID: pid_t = getpid()) throws {
        root = URL(fileURLWithPath: "/private/tmp/orca-rpc-\(UUID().uuidString.prefix(8))")
        executable = root.appendingPathComponent("Orca.app/Contents/Resources/app.asar.unpacked/bin/orca")
        metadata = root.appendingPathComponent("orca-runtime.json")
        endpoint = root.appendingPathComponent("o-\(endpointPID)-abcd.sock")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data().write(to: executable); chmod(executable.path, 0o700)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: executable.path)
        let desktopExecutable = root.appendingPathComponent("Orca.app/Contents/MacOS/Orca")
        try FileManager.default.createDirectory(at: desktopExecutable.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data().write(to: desktopExecutable); chmod(desktopExecutable.path, 0o700)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: desktopExecutable.path)
        try writeBuild(); try writeMetadata(pid: endpointPID)
    }
    func createClaudeProfile() throws -> URL {
        let base = root.appendingPathComponent("claude-profiles/account-1", isDirectory: true)
        let home = base.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try writeJSON(["version": 1, "accountId": "account-1", "runtime": "host"], to: base.appendingPathComponent("profile.json"))
        return home
    }
    func writeBuild(version: String = "1.4.229", commit: String = "37c314bcc96063c42c468e564df2c34bac8ef8a1", daemon: Int = 48,
                    appId: String = "com.stablyai.orca", platform: String = "darwin", formatVersion: Int = 1) throws {
        try writeJSON(["formatVersion": formatVersion, "appId": appId, "version": version, "commit": commit, "platform": platform, "daemonProtocolVersion": daemon], to: buildManifest)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: buildManifest.path)
    }
    func writeMetadata(pid: Int32 = getpid(), endpoint: String? = nil) throws {
        try writeJSON(["runtimeId": runtime, "pid": pid, "authToken": Self.token, "startedAt": Date().timeIntervalSince1970 * 1000, "transports": [["kind": "unix", "endpoint": endpoint ?? self.endpoint.path]]], to: metadata)
    }
    func writeJSON(_ object: Any, to url: URL) throws { try JSONSerialization.data(withJSONObject: object).write(to: url); chmod(url.path, 0o600) }
    func response(_ request: [String: Any], result: [String: Any], runtime: String? = nil) -> Data {
        try! JSONSerialization.data(withJSONObject: ["id": request["id"]!, "ok": true, "result": result, "_meta": ["runtimeId": runtime ?? self.runtime]]) + Data([10])
    }
    func serve(count: Int = 1, reply: @escaping @Sendable ([String: Any]) -> Data) throws {
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: endpoint.path.utf8); $0[endpoint.path.utf8.count] = 0 }
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, listen(listener, 8) == 0 else { throw NSError(domain: "fixture socket", code: Int(errno)) }
        chmod(endpoint.path, 0o600)
        let descriptor = listener
        DispatchQueue.global().async {
            var handled = 0
            while handled < count {
                let fd = accept(descriptor, nil, nil); guard fd >= 0 else { return }; defer { close(fd) }
                var noSignal: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
                var data = Data(); var byte: UInt8 = 0
                while read(fd, &byte, 1) == 1 && byte != 10 { data.append(byte) }
                guard let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let result: Data
                if request["method"] as? String == "status.get" {
                    self.statusRequestCount += 1
                    self.afterStatus?()
                    result = self.response(request, result: ["runtimeId": self.runtime, "appVersion": self.statusVersion, "runtimeProtocolVersion": self.statusProtocol, "hostPlatform": "darwin"])
                } else {
                    handled += 1
                    result = reply(request)
                }
                result.withUnsafeBytes { buffer in
                    var sent = 0
                    while sent < buffer.count { let n = write(fd, buffer.baseAddress!.advanced(by: sent), buffer.count - sent); if n <= 0 { break }; sent += n }
                }
            }
        }
    }
    func clean() { if listener >= 0 { close(listener) }; try? FileManager.default.removeItem(at: root) }
}
