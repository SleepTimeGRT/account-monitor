import Foundation
import MonitorCore

/// A previously observed account identity. Credentials stay in the official CLI's configuration.
struct ClaudeUsageAccount: Codable, Sendable {
    let accountID: String?
    let email: String
    let isSelected: Bool

    init?(row: AccountRow) {
        guard row.provider == .claude, !row.needsSignIn, let email = row.chromeEmail else { return nil }
        accountID = row.orcaAccountID
        self.email = email
        isSelected = row.isSelected
    }

    var row: AccountRow {
        AccountRow(id: accountID.map { AccountRow.managedID(.claude, $0) } ?? AccountRow.systemID(.claude),
                   name: email, chromeEmail: email, orcaAccountID: accountID,
                   needsSignIn: false, usage: nil, isSelected: isSelected)
    }

    static func read(_ account: ClaudeUsageAccount) async throws -> UsageSnapshot {
        let executable = try ClaudeTerminalConfiguration.executable()
        let directory = try account.accountID.map { id in
            // The local verification uses the profile marker and does not contact the Orca runtime.
            try OrcaLocalRPCClient(orcaExecutable: executable).verifiedLocalClaudeConfigDirectory(accountID: id)
        }
        return try await ClaudeCLIUsage.read(executable: executable, configDirectory: directory, expectedEmail: account.email)
    }
}
