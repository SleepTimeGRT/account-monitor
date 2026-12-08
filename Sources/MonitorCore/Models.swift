import Foundation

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

    public init(windows: [QuotaWindow], observedAt: Date, source: String, email: String? = nil, error: String? = nil) {
        self.windows = windows; self.observedAt = observedAt; self.source = source; self.email = email; self.error = error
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
    public init(id: String, email: String, needsSignIn: Bool, runtime: String) {
        self.id = id; self.email = email; self.needsSignIn = needsSignIn; self.runtime = runtime
    }
}

public struct OrcaSnapshot: Codable, Equatable, Sendable {
    public let accounts: [OrcaAccount]
    public let usageByAccountID: [String: UsageSnapshot]
    public let systemUsage: UsageSnapshot?
    public let selectedAccountID: String?
    public let warnings: [String]
    public init(accounts: [OrcaAccount], usageByAccountID: [String: UsageSnapshot], systemUsage: UsageSnapshot?, selectedAccountID: String?, warnings: [String]) {
        self.accounts = accounts; self.usageByAccountID = usageByAccountID; self.systemUsage = systemUsage
        self.selectedAccountID = selectedAccountID; self.warnings = warnings
    }
}
