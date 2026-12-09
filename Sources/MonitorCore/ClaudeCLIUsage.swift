import Darwin
import Foundation

public enum ClaudeCLIUsageError: Error, LocalizedError, Sendable, Equatable {
    case identityMismatch, setupRequired, unsupportedCLI, unsupportedScreen, timedOut, outputLimit, processFailure, workspaceUnavailable

    public var errorDescription: String? {
        switch self {
        case .identityMismatch: "Claude CLI의 로그인 계정이 사용량 계정과 일치하지 않습니다."
        case .setupRequired: "사용량 조회 설정에서 이 계정의 작업 폴더 승인을 완료하세요."
        case .unsupportedCLI: "Claude CLI를 최신 버전으로 업데이트하세요."
        case .unsupportedScreen: "Claude CLI 사용량 화면을 해석할 수 없습니다."
        case .timedOut: "Claude CLI 사용량 조회 시간이 초과되었습니다."
        case .outputLimit: "Claude CLI 출력 크기를 초과했습니다."
        case .processFailure: "Claude CLI 사용량 조회를 완료하지 못했습니다."
        case .workspaceUnavailable: "Claude CLI 작업 폴더를 준비할 수 없습니다."
        }
    }
}

public enum ClaudeCLIUsage {
    public static var workspace: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/account-monitor/CLI Workspace", isDirectory: true)
    }

    /// Foreground setup uses the same isolated CLI startup as a background usage read.
    public static var setupArguments: [String] {
        ["--safe-mode", "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--no-chrome", "--tools", ""]
    }

    public static func read(executable: URL, configDirectory: URL?, expectedEmail: String) async throws -> UsageSnapshot {
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let legacyWorkspace = support.appendingPathComponent("Claude Account Monitor/Usage Workspace", isDirectory: true)
        return try await read(executable: executable, configDirectory: configDirectory, expectedEmail: expectedEmail,
                              workspace: workspace, legacyWorkspace: legacyWorkspace)
    }

    static func read(executable: URL, configDirectory: URL?, expectedEmail: String, workspace: URL,
                     legacyWorkspace: URL? = nil) async throws -> UsageSnapshot {
        do {
            return try await readUsage(executable: executable, configDirectory: configDirectory,
                                       expectedEmail: expectedEmail, workspace: workspace)
        } catch ClaudeCLIUsageError.setupRequired {
            // Claude keeps trust per workspace. Let the CLI check its existing approval in the old folder.
            guard let legacyWorkspace, (try? validateDirectory(legacyWorkspace)) != nil else {
                throw ClaudeCLIUsageError.setupRequired
            }
            return try await readUsage(executable: executable, configDirectory: configDirectory,
                                       expectedEmail: expectedEmail, workspace: legacyWorkspace)
        }
    }

    private static func readUsage(executable: URL, configDirectory: URL?, expectedEmail: String,
                                  workspace: URL) async throws -> UsageSnapshot {
        try Task.checkCancellation()
        let directory = configDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        try validateDirectory(directory)
        try prepareWorkspace(workspace)
        let email = expectedEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !email.isEmpty else { throw ClaudeCLIUsageError.identityMismatch }
        let environment = environment(configDirectory: directory)
        let before = try await auth(executable: executable, environment: environment, workspace: workspace, expectedEmail: email)
        let help = try await run(executable: executable, arguments: ["--help"], environment: environment, workspace: workspace)
        let capabilities = String(decoding: help.stdout, as: UTF8.self)
        guard help.exitCode == 0,
              ["--safe-mode", "--strict-mcp-config", "--mcp-config", "--no-chrome", "--tools"].allSatisfy(capabilities.contains) else {
            throw ClaudeCLIUsageError.unsupportedCLI
        }
        let child = try CLIUsageCommand(executable: executable,
                                        arguments: setupArguments + ["--", "/usage"],
                                        environment: environment, directory: workspace, terminal: true)
        let screen = CLIUsageStableScreen()
        let output = try await child.collect(timeout: 25) { screen.isReady($0) }
        guard output.exitCode == 0 else { throw ClaudeCLIUsageError.processFailure }
        let usage = try UsageParser.parse(String(decoding: output.stdout, as: UTF8.self))
        try validateDirectory(directory)
        let after = try await auth(executable: executable, environment: environment, workspace: workspace, expectedEmail: email)
        guard before.organization == after.organization else { throw ClaudeCLIUsageError.identityMismatch }
        try Task.checkCancellation()
        return UsageSnapshot(windows: usage.windows, observedAt: usage.observedAt, source: usage.source,
                             email: expectedEmail, error: usage.error, planType: before.subscription)
    }

    public static func environment(configDirectory: URL, inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let allowed = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "CLAUDECODE"]
        var result = inherited.filter { allowed.contains($0.key) }
        let home = inherited["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        result["HOME"] = home
        result["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        result["CLAUDE_CONFIG_DIR"] = configDirectory.path
        result["CLAUDE_CODE_SAFE_MODE"] = "1"
        result["TERM"] = "xterm-256color"
        result["NO_COLOR"] = "1"
        return result
    }

    private struct AuthIdentity {
        let subscription: String?
        let organization: String?
    }

    private static func auth(executable: URL, environment: [String: String], workspace: URL, expectedEmail: String) async throws -> AuthIdentity {
        let output = try await run(executable: executable, arguments: ["auth", "status", "--json"], environment: environment, workspace: workspace)
        guard output.exitCode == 0, let raw = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any],
              raw["loggedIn"] as? Bool == true,
              (raw["authMethod"] as? String)?.lowercased() == "claude.ai",
              let email = raw["email"] as? String,
              email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expectedEmail,
              raw["apiProvider"] == nil || (raw["apiProvider"] as? String)?.lowercased() == "firstparty" else {
            throw ClaudeCLIUsageError.identityMismatch
        }
        let organizationID = (raw["orgId"] ?? raw["organizationId"]) as? String
        let organizationName = (raw["orgName"] ?? raw["organizationName"]) as? String
        return AuthIdentity(subscription: raw["subscriptionType"] as? String,
                            organization: organizationID ?? organizationName)
    }

    private static func run(executable: URL, arguments: [String], environment: [String: String], workspace: URL) async throws -> CLIUsageCommandOutput {
        try Task.checkCancellation()
        let child = try CLIUsageCommand(executable: executable, arguments: arguments, environment: environment, directory: workspace, terminal: false)
        return try await child.collect(timeout: 8)
    }

    private static func validateDirectory(_ directory: URL) throws {
        var info = stat()
        guard directory.isFileURL, lstat(directory.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
            throw ClaudeCLIUsageError.workspaceUnavailable
        }
    }

    private static func prepareWorkspace(_ workspace: URL) throws {
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try validateDirectory(workspace)
        } catch { throw ClaudeCLIUsageError.workspaceUnavailable }
    }
}

struct CLIUsageCommandOutput: Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

private final class CLIUsageStableScreen: @unchecked Sendable {
    private let lock = NSLock()
    private var previous = Data()
    private var changed = Date()

    func isReady(_ data: Data) -> Bool {
        lock.withLock {
            let screen = String(decoding: data, as: UTF8.self)
            if UsageParser.blocked(screen) { return true }
            if data != previous { previous = data; changed = Date(); return false }
            return Date().timeIntervalSince(changed) >= 0.35 && (try? UsageParser.parse(screen)) != nil
        }
    }
}
