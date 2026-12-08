import Foundation
import CoreFoundation

public enum OrcaSnapshotError: Error, LocalizedError {
    case invalidResponse
    public var errorDescription: String? { "Orca returned an unsupported account snapshot." }
}

/// Reads the public account-list response without changing Orca's selected account.
/// Unknown fields are tolerated; absent quota and missing timestamps remain unknown.
public enum OrcaSnapshotParser {
    public static func parse(_ data: Data) throws -> OrcaSnapshot {
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (envelope["ok"] as? Bool) != false,
              let result = envelope["result"] as? [String: Any] else { throw OrcaSnapshotError.invalidResponse }
        return try parse(result: result)
    }

    public static func parse(result: [String: Any]) throws -> OrcaSnapshot {
        let claudeRoster = (result["claude"] as? [String: Any])?["accounts"] as? [[String: Any]]
        let codexRoster = (result["codex"] as? [String: Any])?["accounts"] as? [[String: Any]]
        let limits = result["rateLimits"] as? [String: Any]
        // Builds differ in which providers they report; reject only a response with none of them.
        guard claudeRoster != nil || codexRoster != nil || limits != nil else { throw OrcaSnapshotError.invalidResponse }
        var warnings: [String] = []
        let claude = parseClaude(result: result, warnings: &warnings)
        var others: [ProviderAccounts] = []
        if let codex = parseCodex(result: result, warnings: &warnings) { others.append(codex) }
        if let antigravity = parseAntigravity(result: result, warnings: &warnings) { others.append(antigravity) }
        return OrcaSnapshot(accounts: claude.accounts, usageByAccountID: claude.usageByAccountID, systemUsage: claude.systemUsage,
                            selectedAccountID: claude.selectedAccountID, warnings: warnings, others: others)
    }

    private static func parseClaude(result: [String: Any], warnings: inout [String]) -> ProviderAccounts {
        guard let claude = result["claude"] as? [String: Any],
              let roster = claude["accounts"] as? [[String: Any]] else {
            return ProviderAccounts(provider: .claude, accounts: [], usageByAccountID: [:], systemUsage: nil, selectedAccountID: nil)
        }
        var accounts: [OrcaAccount] = []
        let idCounts = Dictionary(grouping: roster.compactMap { $0["id"] as? String }, by: { $0 }).mapValues(\.count)
        for entry in roster {
            guard let id = entry["id"] as? String, !id.isEmpty, idCounts[id] == 1 else {
                warnings.append("An Orca account has a missing or duplicate ID; its usage was ignored.")
                continue
            }
            let runtime = entry["managedAuthRuntime"] as? String ?? "host"
            accounts.append(OrcaAccount(id: id, email: entry["email"] as? String ?? "", needsSignIn: (entry["needsSignIn"] as? Bool ?? false) || (entry["runsOnSystemDefault"] as? Bool ?? false), runtime: runtime))
        }
        let byID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let selection: Any?
        if let runtimeSelection = claude["activeAccountIdsByRuntime"] as? [String: Any], runtimeSelection.keys.contains("host") {
            selection = runtimeSelection["host"]
        } else {
            selection = claude["activeAccountId"]
        }
        let selected = selection as? String
        let selectionIsKnown = selection is NSNull || (selected != nil)
        let limits = result["rateLimits"] as? [String: Any] ?? [:]
        var usage: [String: UsageSnapshot] = [:]
        var systemUsage: UsageSnapshot?
        if let active = limits["claude"] as? [String: Any] {
            let target = limits["claudeTarget"] as? [String: Any]
            if target?["runtime"] as? String == "host", selectionIsKnown {
                if let selected {
                    if let account = byID[selected], account.runtime == "host", !account.needsSignIn {
                        usage[selected] = snapshot(active, email: account.email, warnings: &warnings)
                    } else if let account = byID[selected], account.runtime == "host", !(roster.first { $0["id"] as? String == selected }?["runsOnSystemDefault"] as? Bool ?? false) {
                        // needsSignIn is a separate auth state; retained quota still has its original age.
                        usage[selected] = snapshot(active, email: account.email, warnings: &warnings)
                    } else {
                        warnings.append("Orca's selected account could not be safely matched to the host roster.")
                    }
                } else {
                    systemUsage = snapshot(active, email: claude["systemDefaultEmail"] as? String, warnings: &warnings)
                }
            } else {
                warnings.append("Orca's active quota target is absent or belongs to another runtime; it was not assigned.")
            }
        }
        let inactive = limits["inactiveClaudeAccounts"] as? [[String: Any]] ?? []
        let inactiveCounts = Dictionary(grouping: inactive.compactMap { $0["accountId"] as? String }, by: { $0 }).mapValues(\.count)
        for entry in inactive {
            // While a managed account is selected, Orca keeps the host System default login's usage under a fixed key.
            if let id = entry["accountId"] as? String, id == hostSystemDefaultUsageID[.claude], inactiveCounts[id] == 1 {
                if systemUsage == nil, let raw = entry["rateLimits"] as? [String: Any], case .system = readingSlot(raw, fallback: NSNull()) {
                    systemUsage = snapshot(raw, email: claude["systemDefaultEmail"] as? String, warnings: &warnings)
                }
                continue
            }
            guard let id = entry["accountId"] as? String, inactiveCounts[id] == 1,
                  let account = byID[id], account.runtime == "host", id != selected else {
                warnings.append("An inactive Orca usage record could not be safely matched to a host account.")
                continue
            }
            guard let raw = entry["rateLimits"] as? [String: Any] else { continue }
            // The wrapper's updatedAt may be a failed refresh. Only the quota's timestamp is authoritative.
            usage[id] = snapshot(raw, email: account.email, warnings: &warnings)
        }
        return ProviderAccounts(provider: .claude, accounts: accounts, usageByAccountID: usage, systemUsage: systemUsage, selectedAccountID: selected)
    }

    /// Codex readings carry the account slot they were read for (`readingAccount`); a null slot is the system default login.
    private static func parseCodex(result: [String: Any], warnings: inout [String]) -> ProviderAccounts? {
        guard let codex = result["codex"] as? [String: Any] else { return nil }
        let roster = codex["accounts"] as? [[String: Any]] ?? []
        var accounts: [OrcaAccount] = []
        let idCounts = Dictionary(grouping: roster.compactMap { $0["id"] as? String }, by: { $0 }).mapValues(\.count)
        for entry in roster {
            guard let id = entry["id"] as? String, !id.isEmpty, idCounts[id] == 1 else {
                warnings.append("A Codex account has a missing or duplicate ID; its usage was ignored.")
                continue
            }
            let runtime = entry["managedHomeRuntime"] as? String ?? entry["managedAuthRuntime"] as? String ?? "host"
            accounts.append(OrcaAccount(id: id, email: entry["email"] as? String ?? "",
                                        needsSignIn: entry["needsSignIn"] as? Bool ?? false, runtime: runtime,
                                        displayName: entry["workspaceLabel"] as? String))
        }
        let byID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let selection: Any?
        if let runtimeSelection = codex["activeAccountIdsByRuntime"] as? [String: Any], runtimeSelection.keys.contains("host") {
            selection = runtimeSelection["host"]
        } else {
            selection = codex["activeAccountId"]
        }
        let selected = selection as? String
        let systemDefault = codex["systemDefault"] as? [String: Any]
        let limits = result["rateLimits"] as? [String: Any] ?? [:]
        var usage: [String: UsageSnapshot] = [:]
        var systemUsage: UsageSnapshot?
        var activeID: String?
        if let active = limits["codex"] as? [String: Any], hasReading(active) {
            let target = limits["codexTarget"] as? [String: Any]
            if target == nil || target?["runtime"] as? String == "host" {
                switch readingSlot(active, fallback: selection) {
                case .system:
                    systemUsage = snapshot(active, email: systemDefault?["email"] as? String, warnings: &warnings)
                case .account(let id):
                    if let account = byID[id], account.runtime == "host" {
                        activeID = id
                        usage[id] = snapshot(active, email: account.email, warnings: &warnings)
                    } else {
                        warnings.append("Codex's active reading could not be safely matched to the host roster.")
                    }
                case .unknown:
                    warnings.append("Codex's active reading has no attributable account; it was not assigned.")
                }
            } else {
                warnings.append("Codex's active quota target belongs to another runtime; it was not assigned.")
            }
        }
        let inactive = limits["inactiveCodexAccounts"] as? [[String: Any]] ?? []
        let inactiveCounts = Dictionary(grouping: inactive.compactMap { $0["accountId"] as? String }, by: { $0 }).mapValues(\.count)
        for entry in inactive {
            if let id = entry["accountId"] as? String, id == hostSystemDefaultUsageID[.codex], inactiveCounts[id] == 1 {
                if systemUsage == nil, let raw = entry["rateLimits"] as? [String: Any], case .system = readingSlot(raw, fallback: NSNull()) {
                    systemUsage = snapshot(raw, email: systemDefault?["email"] as? String, warnings: &warnings)
                }
                continue
            }
            guard let id = entry["accountId"] as? String, inactiveCounts[id] == 1,
                  let account = byID[id], account.runtime == "host", id != activeID else {
                warnings.append("An inactive Codex usage record could not be safely matched to a host account.")
                continue
            }
            guard let raw = entry["rateLimits"] as? [String: Any] else { continue }
            if case .account(let readID) = readingSlot(raw, fallback: id), readID == id {
                usage[id] = snapshot(raw, email: account.email, warnings: &warnings)
            } else {
                warnings.append("An inactive Codex reading belongs to a different account slot; it was ignored.")
            }
        }
        return ProviderAccounts(provider: .codex, accounts: accounts, usageByAccountID: usage, systemUsage: systemUsage, selectedAccountID: selected)
    }

    /// Antigravity reports saved accounts with their own cached readings; the live reading names its login when known.
    private static func parseAntigravity(result: [String: Any], warnings: inout [String]) -> ProviderAccounts? {
        guard let limits = result["rateLimits"] as? [String: Any] else { return nil }
        if let target = limits["antigravityTarget"] as? [String: Any], target["runtime"] as? String != "host" {
            warnings.append("Antigravity's quota target belongs to another runtime; it was not assigned.")
            return nil
        }
        let saved = limits["antigravityAccounts"] as? [[String: Any]] ?? []
        let live = limits["antigravity"] as? [String: Any]
        let liveAccount = (live?["usageMetadata"] as? [String: Any])?["account"] as? [String: Any]
        let liveID = liveAccount?["id"] as? String
        var accounts: [OrcaAccount] = []
        var usage: [String: UsageSnapshot] = [:]
        var selected: String?
        let idCounts = Dictionary(grouping: saved.compactMap { $0["accountId"] as? String }, by: { $0 }).mapValues(\.count)
        for entry in saved {
            guard let id = entry["accountId"] as? String, !id.isEmpty, idCounts[id] == 1 else {
                warnings.append("An Antigravity account has a missing or duplicate ID; its usage was ignored.")
                continue
            }
            let email = entry["email"] as? String ?? ""
            accounts.append(OrcaAccount(id: id, email: email, needsSignIn: false, runtime: "host",
                                        displayName: entry["displayName"] as? String))
            if entry["selected"] as? Bool ?? entry["active"] as? Bool ?? false { selected = id }
            if let live, liveID == id, hasReading(live) {
                usage[id] = snapshot(live, email: email, warnings: &warnings)
            } else if let raw = entry["rateLimits"] as? [String: Any] {
                usage[id] = snapshot(raw, email: email, warnings: &warnings)
            }
        }
        var systemUsage: UsageSnapshot?
        if let live, hasReading(live), liveID == nil || !accounts.contains(where: { $0.id == liveID }) {
            systemUsage = snapshot(live, email: liveAccount?["email"] as? String, warnings: &warnings)
        }
        guard !accounts.isEmpty || systemUsage != nil else { return nil }
        return ProviderAccounts(provider: .antigravity, accounts: accounts, usageByAccountID: usage, systemUsage: systemUsage, selectedAccountID: selected)
    }

    /// Orca's inactive-usage keys for each provider's host System default login (`HOST_SYSTEM_DEFAULT_USAGE_IDS`).
    static let hostSystemDefaultUsageID: [UsageProvider: String] = [.claude: "claude-system-default", .codex: "codex-system-default"]

    private enum ReadingSlot { case system, account(String), unknown }

    private static func readingSlot(_ raw: [String: Any], fallback: Any?) -> ReadingSlot {
        let metadata = raw["usageMetadata"] as? [String: Any]
        if let reading = metadata?["readingAccount"] as? [String: Any] ?? metadata?["attemptedAccount"] as? [String: Any] {
            if let runtime = reading["runtime"] as? String, runtime != "host" { return .unknown }
            if let id = reading["accountId"] as? String { return id.isEmpty ? .unknown : .account(id) }
            return reading["accountId"] is NSNull || reading["accountId"] == nil ? .system : .unknown
        }
        // Older builds omit the slot; fall back to the runtime selection like the Claude target.
        if let id = fallback as? String { return id.isEmpty ? .unknown : .account(id) }
        return fallback is NSNull ? .system : .unknown
    }

    /// "unavailable" with no windows means the provider is not set up; there is nothing to show.
    private static func hasReading(_ raw: [String: Any]) -> Bool {
        let windowKeys = ["session", "weekly", "fableWeekly", "monthly"]
        if windowKeys.contains(where: { raw[$0] is [String: Any] }) { return true }
        if let buckets = raw["buckets"] as? [Any], !buckets.isEmpty { return true }
        return raw["status"] as? String != "unavailable" && raw["status"] != nil
    }

    private static func snapshot(_ raw: [String: Any], email: String?, warnings: inout [String]) -> UsageSnapshot {
        var windows: [QuotaWindow] = []
        var malformedLimit = false
        let definitions = [("session", "5 hours"), ("weekly", "7 days"), ("fableWeekly", "Fable · 7 days"), ("monthly", "30 days")]
        for (id, title) in definitions {
            guard let value = raw[id], !(value is NSNull) else { continue }
            if let window = window(value, id: id, title: title) { windows.append(window) }
            else {
                malformedLimit = true
                warnings.append("Orca's \(id) quota was invalid and remains unknown.")
            }
        }
        if let rawBuckets = raw["buckets"], !(rawBuckets is NSNull) {
            if let buckets = rawBuckets as? [Any] {
                for (index, bucket) in buckets.enumerated() {
                    guard !(bucket is NSNull) else { continue }
                    let title = (bucket as? [String: Any])?["name"] as? String ?? "Model limit"
                    if let value = window(bucket, id: "bucket-\(index)", title: title) { windows.append(value) }
                    else {
                        malformedLimit = true
                        warnings.append("An Orca model quota was invalid and remains unknown.")
                    }
                }
            } else {
                malformedLimit = true
                warnings.append("Orca's model quotas were invalid and remain unknown.")
            }
        }
        let observed = timestamp(raw["updatedAt"])
        if observed == nil { warnings.append("Orca's quota observation time is unknown.") }
        let metadata = raw["usageMetadata"] as? [String: Any]
        let providerSource = metadata?["source"] as? String ?? metadata?["lastSuccessfulSource"] as? String
        let source = providerSource.map { "orca-cache/\($0)" } ?? "orca-cache"
        let status = raw["status"] as? String
        let error = (malformedLimit ? "An applicable quota limit is incomplete or invalid." : nil)
            ?? raw["error"] as? String
            ?? (observed == nil ? "Quota observation time is unknown." : nil)
            ?? ((status != nil && status != "ok") ? "Orca quota status: \(status!)." : nil)
        // A complete, successful reading that omits a window means the plan has no such limit, not that it is unknown.
        let complete = error == nil && status == "ok" && observed != nil && !windows.isEmpty
        let absent = complete ? Set(definitions.map(\.0).filter { raw[$0] == nil || raw[$0] is NSNull }) : []
        return UsageSnapshot(windows: windows, observedAt: observed ?? Date(timeIntervalSince1970: 0), source: source, email: email, error: error,
                             resetCredits: resetCredits(raw), planType: raw["planType"] as? String, absentWindowIDs: absent)
    }

    /// Codex reports `rateLimitResetCredits`; Claude reports `claudeResetGrants` only while a window is exhausted.
    /// Missing or malformed data stays unknown (nil), never zero.
    static func resetCredits(_ raw: [String: Any]) -> ResetCredits? {
        if let credits = raw["rateLimitResetCredits"] as? [String: Any],
           let count = number(credits["availableCount"]), count >= 0, count < 10_000, count.rounded() == count {
            var next = timestamp(credits["nextExpiresAt"])
            if next == nil, let list = credits["credits"] as? [[String: Any]] {
                next = list.filter { $0["status"] as? String == "available" }.compactMap { timestamp($0["expiresAt"]) }.min()
            }
            return ResetCredits(availableCount: Int(count), nextExpiresAt: next)
        }
        if let state = raw["claudeResetGrants"] as? [String: Any], let grants = state["grants"] as? [[String: Any]] {
            let usable = grants.compactMap { grant -> (Int, Date?)? in
                guard let left = number(grant["resetsLeft"]), left >= 0, left < 10_000, left.rounded() == left else { return nil }
                return (Int(left), timestamp(grant["endsAt"]))
            }
            guard usable.count == grants.count else { return nil }
            let next = usable.filter { $0.0 > 0 }.compactMap(\.1).min()
            return ResetCredits(availableCount: usable.reduce(0) { $0 + $1.0 }, nextExpiresAt: next)
        }
        return nil
    }

    private static func window(_ value: Any, id: String, title: String) -> QuotaWindow? {
        guard let raw = value as? [String: Any], let used = number(raw["usedPercent"]), (0...100).contains(used) else { return nil }
        return QuotaWindow(id: id, title: title, usedPercent: used, resetAt: timestamp(raw["resetsAt"]), resetDescription: raw["resetDescription"] as? String)
    }

    private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    private static func timestamp(_ value: Any?) -> Date? {
        guard let number = number(value), number > 0 else { return nil }
        let seconds = number >= 100_000_000_000 ? number / 1000 : number
        return Date(timeIntervalSince1970: seconds)
    }
}
