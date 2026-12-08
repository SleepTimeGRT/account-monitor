import AppKit
import CryptoKit
import Darwin
import Foundation
import MonitorCore

extension UsageProvider {
    /// The provider's own website, opened in the account's dedicated Chrome profile.
    var webURL: String? {
        switch self {
        case .claude: "https://claude.ai/"
        case .codex: "https://chatgpt.com/codex"
        case .antigravity: nil
        }
    }
}

struct ChromeAccountProfile {
    let directory: URL
    let startURL: String
    private let root: URL

    init(accountID: String, email: String, root: URL, startURL: String = "https://claude.ai/") throws {
        let account = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !account.isEmpty, !identity.isEmpty, root.isFileURL, root.path.hasPrefix("/") else {
            throw ChromeAccountBrowserError.invalidIdentity
        }
        // Length-prefix the fields so distinct identities cannot share an ambiguous key.
        let input = "\(account.utf8.count):\(account)\(identity.utf8.count):\(identity)"
        let key = SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
        self.startURL = startURL
        self.root = root.standardizedFileURL
        directory = self.root.appendingPathComponent(key, isDirectory: true)
    }

    var arguments: [String] {
        ["--user-data-dir=\(directory.path)", "--no-first-run", "--no-default-browser-check",
         "--new-window", startURL]
    }

    func prepare() throws {
        let rootDescriptor = try Self.openDirectory(root)
        defer { close(rootDescriptor) }
        try Self.requirePrivate(rootDescriptor)
        let profileDescriptor = try Self.openChild(directory.lastPathComponent, parent: rootDescriptor)
        defer { close(profileDescriptor) }
        try Self.requirePrivate(profileDescriptor)
    }

    private static func openDirectory(_ url: URL) throws -> Int32 {
        var descriptor = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw ChromeAccountBrowserError.profileDirectory }
        // Foundation can abbreviate these canonical macOS paths to their system symlinks.
        // Walk the real directories so O_NOFOLLOW still rejects all profile symlinks.
        let path = url.path
        let directoryPath = path == "/tmp" || path.hasPrefix("/tmp/") || path == "/var" || path.hasPrefix("/var/")
            ? "/private" + path : path
        do {
            for component in directoryPath.split(separator: "/").map(String.init) {
                let child = try openChild(component, parent: descriptor)
                close(descriptor)
                descriptor = child
            }
            return descriptor
        } catch {
            close(descriptor)
            throw ChromeAccountBrowserError.profileDirectory
        }
    }

    private static func openChild(_ name: String, parent: Int32) throws -> Int32 {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            throw ChromeAccountBrowserError.profileDirectory
        }
        if mkdirat(parent, name, 0o700) != 0 && errno != EEXIST {
            throw ChromeAccountBrowserError.profileDirectory
        }
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw ChromeAccountBrowserError.profileDirectory }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0,
              attributes.st_uid == geteuid() || attributes.st_uid == 0,
              attributes.st_mode & 0o022 == 0 || (attributes.st_uid == 0 && attributes.st_mode & S_ISVTX != 0) else {
            close(descriptor)
            throw ChromeAccountBrowserError.profileDirectory
        }
        return descriptor
    }

    private static func requirePrivate(_ descriptor: Int32) throws {
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_uid == geteuid(),
              attributes.st_mode & 0o077 == 0 else { throw ChromeAccountBrowserError.profileDirectory }
    }
}

enum ChromeAccountBrowserError: Error, LocalizedError {
    case invalidIdentity, unavailable, profileDirectory, launchFailed

    var errorDescription: String? {
        switch self {
        case .invalidIdentity: "계정 이메일을 확인한 뒤 Chrome을 열어 주세요."
        case .unavailable: "Google Chrome을 설치한 뒤 다시 열어 주세요."
        case .profileDirectory: "계정별 Chrome 폴더를 안전하게 준비할 수 없습니다."
        case .launchFailed: "계정별 Chrome 창을 열지 못했습니다."
        }
    }
}

@MainActor
enum ChromeAccountBrowser {
    static func open(accountID: String, email: String, provider: UsageProvider = .claude, profileRoot: URL? = nil) async throws {
        guard let startURL = provider.webURL else { throw ChromeAccountBrowserError.unavailable }
        let manager = FileManager.default
        let candidates = [
            URL(fileURLWithPath: "/Applications/Google Chrome.app", isDirectory: true),
            manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Google Chrome.app", isDirectory: true)
        ]
        guard let application = candidates.first(where: {
            Bundle(url: $0)?.bundleIdentifier == "com.google.Chrome"
                && manager.isExecutableFile(atPath: $0.appendingPathComponent("Contents/MacOS/Google Chrome").path)
        }) else { throw ChromeAccountBrowserError.unavailable }
        let root = profileRoot ?? manager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/account-monitor/Chrome Profiles", isDirectory: true)
        let profile = try ChromeAccountProfile(accountID: accountID, email: email, root: root, startURL: startURL)
        try profile.prepare()

        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        options.arguments = profile.arguments
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.openApplication(at: application, configuration: options) { app, error in
                guard app != nil, error == nil else {
                    continuation.resume(throwing: ChromeAccountBrowserError.launchFailed)
                    return
                }
                continuation.resume()
            }
        }
    }
}
