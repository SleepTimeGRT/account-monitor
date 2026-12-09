import Foundation
import Darwin

/// No server-provided error text or codes are retained because either can contain credentials.
public enum OrcaRPCError: Error, LocalizedError, Sendable, Equatable {
    case validation, transport, remote
    public var errorDescription: String? {
        switch self {
        case .validation: "Orca local runtime could not be verified."
        case .transport: "Orca did not return a verified cache snapshot."
        case .remote: "Orca rejected the usage request."
        }
    }
}

public struct OrcaLocalRPCClient: Sendable {
    let orcaExecutable: URL
    let userDataDirectory: URL
    let socketDirectory: URL
    let timeout: TimeInterval
    /// Provider refreshes wait for network probes (Codex inactive homes can be slow).
    let refreshTimeout: TimeInterval
    private let fixtureRuntimeExecutable: URL?
    public init(orcaExecutable: URL, userDataDirectory: URL? = nil) {
        let root = userDataDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/orca")
        self.orcaExecutable = orcaExecutable; self.userDataDirectory = root; self.socketDirectory = root; self.timeout = 10
        self.refreshTimeout = 60
        self.fixtureRuntimeExecutable = nil
    }
    init(orcaExecutable: URL, userDataDirectory: URL, socketDirectory: URL, timeout: TimeInterval, fixtureRuntimeExecutable: URL) {
        self.orcaExecutable = orcaExecutable; self.userDataDirectory = userDataDirectory; self.socketDirectory = socketDirectory; self.timeout = timeout
        self.refreshTimeout = timeout
        self.fixtureRuntimeExecutable = fixtureRuntimeExecutable
    }
    /// Reads Orca's existing snapshot without asking any provider for new usage.
    public func readCachedSnapshot() async throws -> OrcaSnapshot {
        try await snapshot(params: ["refreshUsage": false, "refreshStaleUsage": false])
    }

    /// Asks Orca to refresh one provider's active and inactive accounts, then returns the full snapshot.
    /// Builds are accepted optimistically; a build without provider-scoped refresh rejects the request remotely.
    public func refreshSnapshot(provider: UsageProvider) async throws -> OrcaSnapshot {
        try await snapshot(params: ["refreshUsage": false, "refreshStaleUsage": false, "refreshProvider": provider.rawValue],
                           timeout: refreshTimeout)
    }

    public func refreshClaudeSnapshot() async throws -> OrcaSnapshot {
        try await refreshSnapshot(provider: .claude)
    }

    /// Resolves an existing host-managed profile without reading Claude authentication data.
    public func verifiedClaudeConfigDirectory(accountID: String, expectedEmail: String) async throws -> URL {
        let email = expectedEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try Self.validateManagedAccountID(accountID)
        guard !email.isEmpty else { throw OrcaRPCError.validation }
        let result = try await call("accounts.list", params: ["refreshUsage": false, "refreshStaleUsage": false])
        guard let claude = result["claude"] as? [String: Any],
              let roster = claude["accounts"] as? [[String: Any]] else { throw OrcaRPCError.validation }
        let matches = roster.filter { $0["id"] as? String == accountID }
        guard matches.count == 1, let account = matches.first,
              account["managedAuthRuntime"] as? String == "host",
              account["runsOnSystemDefault"] as? Bool != true,
              let actualEmail = account["email"] as? String,
              actualEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == email else {
            throw OrcaRPCError.validation
        }

        return try verifiedLocalClaudeConfigDirectory(accountID: accountID)
    }

    /// Validates a host profile on disk while Orca is unavailable. The caller must independently
    /// verify the official CLI's signed-in identity before attributing usage to an account.
    public func verifiedLocalClaudeConfigDirectory(accountID: String) throws -> URL {
        try Self.validateManagedAccountID(accountID)
        try Self.securePath(userDataDirectory, directory: true)
        let profiles = userDataDirectory.appendingPathComponent("claude-profiles", isDirectory: true)
        let profile = profiles.appendingPathComponent(accountID, isDirectory: true)
        let home = profile.appendingPathComponent("home", isDirectory: true)
        for directory in [profiles, profile, home] {
            try Self.securePath(directory, directory: true)
        }
        let marker = try Self.readObject(profile.appendingPathComponent("profile.json"), privateFile: true)
        guard marker["version"] as? Int == 1, marker["accountId"] as? String == accountID,
              marker["runtime"] as? String == "host",
              marker["distro"] == nil || marker["distro"] is NSNull else { throw OrcaRPCError.validation }
        return home
    }

    private static func validateManagedAccountID(_ accountID: String) throws {
        guard !accountID.isEmpty, accountID != "system", accountID.utf8.count <= 256,
              accountID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            throw OrcaRPCError.validation
        }
    }

    private func snapshot(params: [String: Any], timeout: TimeInterval? = nil) async throws -> OrcaSnapshot {
        let result = try await call("accounts.list", params: params, timeout: timeout)
        return try OrcaSnapshotParser.parse(result: result)
    }

    private struct Build: Equatable {
        let version: String
        let commit: String
        let daemonProtocol: Int
    }

    private struct Discovery {
        let runtimeID: String
        let pid: pid_t
        let endpoint: URL
        let token: String
        let executable: URL
        let startedAt: TimeInterval
        let processStartedAt: TimeInterval
        let build: Build
    }

    private func discover() throws -> Discovery {
        let build = try validateBuild()
        try Self.securePath(userDataDirectory, directory: true)
        let object = try Self.readObject(userDataDirectory.appendingPathComponent("orca-runtime.json"), privateFile: true)
        guard let runtime = object["runtimeId"] as? String, !runtime.isEmpty,
              let pidValue = object["pid"] as? Int, pidValue > 0, pidValue <= Int(Int32.max),
              let token = object["authToken"] as? String, !token.isEmpty, token.utf8.count <= 4096,
              let startedAt = object["startedAt"] as? Double, startedAt > 0,
              startedAt <= Date().timeIntervalSince1970 * 1000 + 60_000,
              let transports = object["transports"] as? [[String: Any]],
              let path = transports.first(where: { $0["kind"] as? String == "unix" })?["endpoint"] as? String,
              kill(pid_t(pidValue), 0) == 0 else { throw OrcaRPCError.validation }
        let sanitized = String(runtime.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }.prefix(4))
        let suffix = sanitized.isEmpty ? "rt" : sanitized
        guard socketDirectory.path == userDataDirectory.path else { throw OrcaRPCError.validation }
        let expected = socketDirectory.appendingPathComponent("o-\(pidValue)-\(suffix).sock")
        guard path == expected.path else { throw OrcaRPCError.validation }
        try Self.securePath(expected, directory: false, socket: true, privateFile: true)
        let runtimeExecutable = try expectedRuntimeExecutable()
        guard try OrcaLocalSocket.processExecutable(pid: pid_t(pidValue)) == runtimeExecutable.path else { throw OrcaRPCError.validation }
        let processStartedAt = try OrcaLocalSocket.processStartTime(pid: pid_t(pidValue))
        try validateBundleAge(runtimeStartedAt: startedAt / 1000, processStartedAt: processStartedAt)
        return Discovery(runtimeID: runtime, pid: pid_t(pidValue), endpoint: expected, token: token, executable: runtimeExecutable, startedAt: startedAt / 1000, processStartedAt: processStartedAt, build: build)
    }

    private func resolvedOrcaExecutable() throws -> URL {
        guard let resolved = realpath(orcaExecutable.path, nil) else { throw OrcaRPCError.validation }
        defer { free(resolved) }
        let executable = URL(fileURLWithPath: String(cString: resolved))
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw OrcaRPCError.validation }
        return executable
    }

    private func resourcesDirectory() throws -> URL {
        let executable = try resolvedOrcaExecutable()
        let parts = executable.pathComponents
        guard let appIndex = parts.firstIndex(where: { $0.hasSuffix(".app") }), parts.count > appIndex + 2, parts[appIndex + 1] == "Contents" else { throw OrcaRPCError.validation }
        let resources = URL(fileURLWithPath: NSString.path(withComponents: Array(parts.prefix(appIndex + 2)))).appendingPathComponent("Resources")
        return resources
    }

    private func expectedRuntimeExecutable() throws -> URL {
        if let fixtureRuntimeExecutable { return fixtureRuntimeExecutable }
        // The desktop executable identifies the process and build serving this socket.
        return try resourcesDirectory().deletingLastPathComponent().appendingPathComponent("MacOS/Orca")
    }

    private func validateBuild() throws -> Build {
        let build = try Self.readObject(resourcesDirectory().appendingPathComponent("orca-local-build.json"), privateFile: false, allowRoot: true)
        guard build["formatVersion"] as? Int == 1, build["appId"] as? String == "com.stablyai.orca",
              build["platform"] as? String == "darwin", let version = build["version"] as? String, !version.isEmpty,
              let commit = build["commit"] as? String, commit.utf8.count == 40,
              commit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let daemonProtocol = build["daemonProtocolVersion"] as? Int, daemonProtocol > 0 else {
            throw OrcaRPCError.validation
        }
        return Build(version: version, commit: commit, daemonProtocol: daemonProtocol)
    }

    private func validateBundleAge(runtimeStartedAt: TimeInterval, processStartedAt: TimeInterval) throws {
        let resources = try resourcesDirectory()
        let files = [resources.appendingPathComponent("orca-local-build.json"), resources.deletingLastPathComponent().appendingPathComponent("MacOS/Orca"), try resolvedOrcaExecutable()]
        for file in files {
            try Self.securePath(file, directory: false, allowRoot: true)
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw OrcaRPCError.validation }
            let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
            guard modified <= runtimeStartedAt, modified <= processStartedAt else { throw OrcaRPCError.validation }
        }
    }

    private func verifyRuntimeStatus(_ discovery: Discovery) throws {
        let status = try rpc(discovery, method: "status.get", params: nil)
        guard status["runtimeId"] as? String == discovery.runtimeID,
              status["appVersion"] as? String == discovery.build.version,
              let runtimeProtocol = status["runtimeProtocolVersion"] as? Int, runtimeProtocol >= 3,
              status["hostPlatform"] as? String == "darwin" else { throw OrcaRPCError.validation }
        // Refuse normal bundle replacement during the probe before the account method is sent.
        guard try validateBuild() == discovery.build else { throw OrcaRPCError.validation }
        try validateBundleAge(runtimeStartedAt: discovery.startedAt, processStartedAt: discovery.processStartedAt)
    }

    private func call(_ method: String, params: [String: Any], timeout: TimeInterval? = nil) async throws -> [String: Any] {
        let discovery = try discover()
        try verifyRuntimeStatus(discovery)
        // Keep the authenticated status and the operation bound to the same discovery snapshot.
        return try rpc(discovery, method: method, params: params, timeout: timeout)
    }

    private func rpc(_ discovery: Discovery, method: String, params: [String: Any]?, timeout: TimeInterval? = nil) throws -> [String: Any] {
        let id = UUID().uuidString
        let request: Data
        do {
            var object: [String: Any] = ["id": id, "method": method, "authToken": discovery.token]
            if let params { object["params"] = params }
            request = try JSONSerialization.data(withJSONObject: object) + Data([10])
        }
        catch { throw OrcaRPCError.validation }
        let response = try OrcaLocalSocket.exchange(endpoint: discovery.endpoint, pid: discovery.pid, executable: discovery.executable, request: request, timeout: timeout ?? self.timeout)
        guard let object = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              object["id"] as? String == id, let ok = object["ok"] as? Bool else { throw OrcaRPCError.transport }
        let metadata = object["_meta"] as? [String: Any]
        if let runtime = metadata?["runtimeId"] as? String, runtime != discovery.runtimeID { throw OrcaRPCError.transport }
        if !ok {
            guard let error = object["error"] as? [String: Any], error["code"] is String, error["message"] is String else { throw OrcaRPCError.transport }
            throw OrcaRPCError.remote
        }
        guard metadata?["runtimeId"] as? String == discovery.runtimeID, let result = object["result"] as? [String: Any] else { throw OrcaRPCError.transport }
        return result
    }

    static func isTrustedOwner(_ owner: uid_t, allowRoot: Bool) -> Bool {
        owner == geteuid() || (allowRoot && owner == 0)
    }

    static func isTrustedDirectoryAncestor(path: String, owner: uid_t, group: gid_t, mode: mode_t) -> Bool {
        guard mode & S_IFMT == S_IFDIR, isTrustedOwner(owner, allowRoot: true) else { return false }
        if mode & 0o022 == 0 { return true }
        if path == "/Applications" {
            // macOS's standard install root is writable by the root-owned admin group.
            // Trust only that exact ancestor, never another group-writable directory.
            return owner == 0 && group == 80 && mode & 0o7777 == 0o775
        }
        // Preserve the existing protected system temporary-directory policy.
        return owner == 0 && mode & S_ISVTX != 0
    }

    private static func readObject(_ url: URL, privateFile: Bool, allowRoot: Bool = false) throws -> [String: Any] {
        try securePath(url, directory: false, privateFile: privateFile, allowRoot: allowRoot)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw OrcaRPCError.validation }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size > 0, info.st_size <= 1_048_576,
              info.st_mode & S_IFMT == S_IFREG,
              isTrustedOwner(info.st_uid, allowRoot: allowRoot),
              info.st_mode & (privateFile ? 0o077 : 0o022) == 0 else { throw OrcaRPCError.validation }
        var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n == 0 { break }
            guard n > 0, data.count + n <= 1_048_576 else { throw OrcaRPCError.validation }
            data.append(contentsOf: buffer.prefix(n))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw OrcaRPCError.validation }
        return object
    }

    private static func securePath(_ url: URL, directory: Bool, socket: Bool = false, privateFile: Bool = false, allowRoot: Bool = false) throws {
        guard url.path.hasPrefix("/"), !url.path.contains("//"), !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw OrcaRPCError.validation }
        var cursor = URL(fileURLWithPath: "/")
        let components = url.pathComponents.dropFirst()
        for (index, component) in components.enumerated() {
            cursor.appendPathComponent(component)
            var info = stat()
            guard lstat(cursor.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { throw OrcaRPCError.validation }
            let final = index == components.count - 1
            if final {
                let expected = directory ? S_IFDIR : (socket ? S_IFSOCK : S_IFREG)
                guard info.st_mode & S_IFMT == expected,
                      isTrustedOwner(info.st_uid, allowRoot: allowRoot),
                      info.st_mode & (privateFile ? 0o077 : 0o022) == 0 else { throw OrcaRPCError.validation }
            } else {
                guard isTrustedDirectoryAncestor(path: cursor.path, owner: info.st_uid, group: info.st_gid, mode: info.st_mode) else { throw OrcaRPCError.validation }
            }
        }
    }
}
