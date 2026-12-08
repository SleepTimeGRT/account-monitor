import Foundation

/// Subscription providers whose usage Orca reports through `accounts.list`.
public enum UsageProvider: String, Codable, CaseIterable, Sendable, Identifiable {
    case claude, codex, antigravity
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }
}

/// Earned usage-limit resets reported by Orca (Codex reset credits or Claude reset grants).
/// Absence means unknown, never zero.
public struct ResetCredits: Codable, Equatable, Sendable {
    public let availableCount: Int
    public let nextExpiresAt: Date?
    public init(availableCount: Int, nextExpiresAt: Date? = nil) {
        self.availableCount = availableCount; self.nextExpiresAt = nextExpiresAt
    }
}

public struct QuotaWindow: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let usedPercent: Double
    public let resetAt: Date?
    public let resetDescription: String?
    public var remainingPercent: Double { 100 - usedPercent }

    public init(id: String, title: String, usedPercent: Double, resetAt: Date? = nil, resetDescription: String? = nil) {
        precondition(usedPercent.isFinite && (0...100).contains(usedPercent), "Quota percentage must be finite and within 0...100")
        self.id = id; self.title = title; self.usedPercent = usedPercent
        self.resetAt = resetAt; self.resetDescription = resetDescription
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let percent = try values.decode(Double.self, forKey: .usedPercent)
        guard percent.isFinite, (0...100).contains(percent) else {
            throw DecodingError.dataCorruptedError(forKey: .usedPercent, in: values, debugDescription: "Invalid quota percentage")
        }
        self.init(id: try values.decode(String.self, forKey: .id), title: try values.decode(String.self, forKey: .title), usedPercent: percent, resetAt: try values.decodeIfPresent(Date.self, forKey: .resetAt), resetDescription: try values.decodeIfPresent(String.self, forKey: .resetDescription))
    }
}

public struct UsageSnapshot: Codable, Equatable, Sendable {
    public let windows: [QuotaWindow]
    public let observedAt: Date
    public let source: String
    public let email: String?
    public let error: String?
    public let resetCredits: ResetCredits?
    /// The provider's subscription tier as Orca reports it (e.g. "pro", "max_20x").
    public let planType: String?
    /// Windows a successful reading did not include, meaning the plan has no such limit (e.g. no 5-hour window on Claude Ultra).
    /// Only set when the reading itself is complete; a failed or partial reading leaves the window unknown.
    public let absentWindowIDs: Set<String>

    public init(windows: [QuotaWindow], observedAt: Date, source: String, email: String? = nil, error: String? = nil,
                resetCredits: ResetCredits? = nil, planType: String? = nil, absentWindowIDs: Set<String> = []) {
        self.windows = windows; self.observedAt = observedAt; self.source = source; self.email = email; self.error = error
        self.resetCredits = resetCredits; self.planType = planType; self.absentWindowIDs = absentWindowIDs
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(windows: try values.decode([QuotaWindow].self, forKey: .windows),
                  observedAt: try values.decode(Date.self, forKey: .observedAt),
                  source: try values.decode(String.self, forKey: .source),
                  email: try values.decodeIfPresent(String.self, forKey: .email),
                  error: try values.decodeIfPresent(String.self, forKey: .error),
                  resetCredits: try values.decodeIfPresent(ResetCredits.self, forKey: .resetCredits),
                  planType: try values.decodeIfPresent(String.self, forKey: .planType),
                  absentWindowIDs: try values.decodeIfPresent(Set<String>.self, forKey: .absentWindowIDs) ?? [])
    }

    /// Anthropic renamed Max 5x to Max and Max 20x to Ultra; Claude Code and Orca still report the old tier IDs.
    private static let renamedClaudePlans = ["max_5x": "Max", "max_20x": "Ultra"]

    /// A short display label for `planType`; unknown tiers are shown as reported.
    public func planLabel(for provider: UsageProvider) -> String? {
        guard let raw = planType?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty, raw.count <= 64,
              raw.lowercased() != "unknown" else { return nil }
        let lower = raw.lowercased()
        if provider == .claude, let renamed = Self.renamedClaudePlans[lower] { return renamed }
        if lower.contains("business") { return "Business" }
        if lower.contains("enterprise") { return "Enterprise" }
        return lower.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " })
            .map { $0 == "chatgpt" ? "ChatGPT" : $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    public func isStale(at date: Date, maxAge: TimeInterval = 600) -> Bool {
        let age = date.timeIntervalSince(observedAt)
        return !age.isFinite || !maxAge.isFinite || maxAge < 0 || age < 0 || age > maxAge
    }
}

public struct OrcaAccount: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let email: String
    public let needsSignIn: Bool
    public let runtime: String
    public let displayName: String?
    public init(id: String, email: String, needsSignIn: Bool, runtime: String, displayName: String? = nil) {
        self.id = id; self.email = email; self.needsSignIn = needsSignIn; self.runtime = runtime; self.displayName = displayName
    }
}

/// One provider's host roster and the readings attributed to it.
public struct ProviderAccounts: Codable, Equatable, Sendable {
    public let provider: UsageProvider
    public let accounts: [OrcaAccount]
    public let usageByAccountID: [String: UsageSnapshot]
    /// The reading for the provider's system-default login, which belongs to no managed account.
    public let systemUsage: UsageSnapshot?
    public let selectedAccountID: String?
    public init(provider: UsageProvider, accounts: [OrcaAccount], usageByAccountID: [String: UsageSnapshot],
                systemUsage: UsageSnapshot?, selectedAccountID: String?) {
        self.provider = provider; self.accounts = accounts; self.usageByAccountID = usageByAccountID
        self.systemUsage = systemUsage; self.selectedAccountID = selectedAccountID
    }
}

public struct OrcaSnapshot: Codable, Equatable, Sendable {
    /// Claude roster and readings.
    public let accounts: [OrcaAccount]
    public let usageByAccountID: [String: UsageSnapshot]
    public let systemUsage: UsageSnapshot?
    public let selectedAccountID: String?
    /// Non-Claude providers (Codex, Antigravity) in display order.
    public let others: [ProviderAccounts]
    public let warnings: [String]
    public init(accounts: [OrcaAccount], usageByAccountID: [String: UsageSnapshot], systemUsage: UsageSnapshot?, selectedAccountID: String?,
                warnings: [String], others: [ProviderAccounts] = []) {
        self.accounts = accounts; self.usageByAccountID = usageByAccountID; self.systemUsage = systemUsage
        self.selectedAccountID = selectedAccountID; self.warnings = warnings; self.others = others
    }

    public var claude: ProviderAccounts {
        ProviderAccounts(provider: .claude, accounts: accounts, usageByAccountID: usageByAccountID,
                         systemUsage: systemUsage, selectedAccountID: selectedAccountID)
    }

    public var providers: [ProviderAccounts] { [claude] + others }
}
