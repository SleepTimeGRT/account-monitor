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
        guard let claude = result["claude"] as? [String: Any],
              let roster = claude["accounts"] as? [[String: Any]] else { throw OrcaSnapshotError.invalidResponse }
        var warnings: [String] = []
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
            guard let id = entry["accountId"] as? String, inactiveCounts[id] == 1,
                  let account = byID[id], account.runtime == "host", id != selected else {
                warnings.append("An inactive Orca usage record could not be safely matched to a host account.")
                continue
            }
            guard let raw = entry["rateLimits"] as? [String: Any] else { continue }
            // The wrapper's updatedAt may be a failed refresh. Only the quota's timestamp is authoritative.
            usage[id] = snapshot(raw, email: account.email, warnings: &warnings)
        }
        return OrcaSnapshot(accounts: accounts, usageByAccountID: usage, systemUsage: systemUsage, selectedAccountID: selected, warnings: warnings)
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
        return UsageSnapshot(windows: windows, observedAt: observed ?? Date(timeIntervalSince1970: 0), source: source, email: email, error: error)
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
