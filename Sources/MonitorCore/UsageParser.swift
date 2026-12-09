import Foundation

public enum UsageParser {
    static func clean(_ value: String) -> String { (try? CLIUsageTerminalScreen.render(value)) ?? "" }
    private static func compact(_ text: String) -> String {
        clean(text).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }
    private static func setupBlocked(_ text: String) -> Bool {
        let text = compact(text)
        return ["trustthefiles", "trustthisfolder", "choosethetextstyle", "securitynotes", "doyoutrust", "quicksafetycheck", "isthisaprojectyoucreatedoroneyoutrust", "yesitrustthisfolder"].contains { text.contains($0) }
    }
    private static func loginBlocked(_ text: String) -> Bool {
        let text = compact(text)
        return ["pleaselogin", "notloggedin", "loginrequired", "selectloginmethod"].contains { text.contains($0) }
    }
    static func blocked(_ text: String) -> Bool { setupBlocked(text) || loginBlocked(text) }
    public static func parse(_ terminal: String, observedAt: Date = Date()) throws -> UsageSnapshot {
        let text = try CLIUsageTerminalScreen.render(terminal)
        guard !setupBlocked(text) else { throw ClaudeCLIUsageError.setupRequired }
        guard !loginBlocked(text) else { throw ClaudeCLIUsageError.identityMismatch }
        let lines = text.components(separatedBy: .newlines)
        var windows: [QuotaWindow] = []
        var malformedLimits: Set<String> = []
        var title: String?
        var percentages: [Double] = []
        var reset: String?
        func append() {
            guard let title else { return }
            let id: String
            if title.lowercased() == "current session" { id = "session" }
            else if title.lowercased().contains("all models") { id = "weekly" }
            else if title.lowercased().contains("fable") { id = "fableWeekly" }
            else { id = title.lowercased().replacingOccurrences(of: " ", with: "_") }
            // Repainted terminal sections may repeat; retain the latest complete section.
            windows.removeAll { $0.id == id }
            guard percentages.count == 1, let used = percentages.first, used.isFinite, (0...100).contains(used) else {
                malformedLimits.insert(id)
                return
            }
            malformedLimits.remove(id)
            windows.append(QuotaWindow(id: id, title: title, usedPercent: used, resetAt: nil, resetDescription: reset))
        }
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            if lower.hasPrefix("current session") || lower.hasPrefix("current week") {
                append(); title = line; percentages = []; reset = nil
            } else if title != nil {
                let pattern = #"(?<![\w.])([+-]?\d+(?:\.\d+)?)\s*%\s*used\b"#
                let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
                for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    if let range = Range(match.range(at: 1), in: line), let value = Double(line[range]) { percentages.append(value) }
                }
                if lower.hasPrefix("resets") { reset = line }
            }
        }
        append()
        guard !windows.isEmpty else { throw ClaudeCLIUsageError.unsupportedScreen }
        return UsageSnapshot(windows: windows, observedAt: observedAt, source: "Claude CLI /usage", email: nil, error: malformedLimits.isEmpty ? nil : "An applicable quota limit is incomplete or invalid.")
    }
}
