import Foundation

public struct OrcaInstallation: Equatable, Sendable {
    public let executable: String
    public let applicationPath: String?

    public init(executable: String, applicationPath: String?) {
        self.executable = executable; self.applicationPath = applicationPath
    }
}

/// Detects the desktop installation without launching it or reading runtime credentials.
/// Runtime compatibility and peer identity must still be checked before using its RPC.
public enum OrcaInstallationDiscovery {
    public static func detect(preferredExecutable: String? = nil,
                              home: URL = FileManager.default.homeDirectoryForCurrentUser,
                              applicationDirectories: [URL]? = nil,
                              searchDirectories: [URL]? = nil) -> OrcaInstallation? {
        let applications = applicationDirectories ?? [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        let search = searchDirectories ?? [URL(fileURLWithPath: "/usr/local/bin"), URL(fileURLWithPath: "/opt/homebrew/bin")]
        var candidates: [String] = []
        if let preferredExecutable, !preferredExecutable.isEmpty { candidates.append(preferredExecutable) }
        candidates += applications.map { $0.appendingPathComponent("Orca.app/Contents/Resources/bin/orca").path }
        candidates += search.map { $0.appendingPathComponent("orca").path }
        return candidates.lazy.compactMap(installation(executable:)).first
    }

    private static func installation(executable: String) -> OrcaInstallation? {
        guard executable.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let cli = URL(fileURLWithPath: executable).resolvingSymlinksInPath().standardizedFileURL
        guard isExecutableFile(cli), cli.lastPathComponent == "orca", cli.deletingLastPathComponent().lastPathComponent == "bin" else { return nil }
        let resources = cli.deletingLastPathComponent().deletingLastPathComponent()
        let contents = resources.deletingLastPathComponent()
        let application = contents.deletingLastPathComponent()
        guard resources.lastPathComponent == "Resources", contents.lastPathComponent == "Contents",
              application.pathExtension == "app",
              let data = try? Data(contentsOf: contents.appendingPathComponent("Info.plist")),
              let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == "com.stablyai.orca",
              plist["CFBundleExecutable"] as? String == "Orca",
              isExecutableFile(contents.appendingPathComponent("MacOS/Orca")) else { return nil }
        return OrcaInstallation(executable: executable, applicationPath: application.path)
    }

    private static func isExecutableFile(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        return FileManager.default.isExecutableFile(atPath: resolved.path)
            && (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
