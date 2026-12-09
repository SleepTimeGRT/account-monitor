import Combine
import Foundation
import MonitorCore

struct AccountRow: Identifiable {
    let id: String
    var provider: UsageProvider = .claude
    let name: String
    let chromeEmail: String?
    let orcaAccountID: String?
    var shortName: String? = nil
    var compactName: String { shortName ?? name }
    var usesClaudeCLI: Bool { usage?.source == "Claude CLI /usage" }
    var canOpenCLI: Bool { provider == .claude && chromeEmail != nil && (orcaAccountID != nil || id == "system") }
    /// Antigravity has no web account page to open.
    var canOpenChrome: Bool { chromeEmail != nil && provider != .antigravity }
    let needsSignIn: Bool
    var usage: UsageSnapshot?
    let isSelected: Bool

    var preferenceID: String {
        // Claude keeps its original IDs so existing hidden-account preferences survive.
        if id == AccountRow.systemID(provider), let chromeEmail {
            return AccountRow.systemID(provider) + ":" + chromeEmail.lowercased()
        }
        return id
    }

    static func provider(forPreferenceID id: String) -> UsageProvider {
        UsageProvider.allCases.first { $0 != .claude && id.hasPrefix($0.rawValue + ":") } ?? .claude
    }

    static func systemID(_ provider: UsageProvider) -> String {
        provider == .claude ? "system" : "\(provider.rawValue):system"
    }

    static func managedID(_ provider: UsageProvider, _ accountID: String) -> String {
        provider == .claude ? "managed:\(accountID)" : "\(provider.rawValue):managed:\(accountID)"
    }

    var status: String {
        if needsSignIn { return "Orca에서 로그인 필요" }
        if usesClaudeCLI { return "Claude CLI /usage" }
        return usage == nil ? "사용량 확인 불가" : "Orca 캐시"
    }

    func quotaNeedsRefresh(at date: Date) -> Bool {
        guard let usage else { return true }
        return usage.error != nil || usage.windows.isEmpty || usage.isStale(at: date)
    }
}

struct ProviderSection: Identifiable {
    struct Entry: Identifiable {
        let index: Int
        let row: AccountRow
        var id: String { row.id }
    }
    let provider: UsageProvider
    let entries: [Entry]
    var id: String { provider.rawValue }
}

struct ClaudeUsageIssue {
    let message: String
    let needsWorkspaceSetup: Bool
}

@MainActor
final class MonitorModel: ObservableObject {
    typealias SnapshotReader = @Sendable (String) async throws -> OrcaSnapshot
    typealias SnapshotRequester = @Sendable (String, UsageProvider) async throws -> OrcaSnapshot
    typealias ClaudeUsageReader = @Sendable (ClaudeUsageAccount) async throws -> UsageSnapshot

    @Published private(set) var rows: [AccountRow] = []
    @Published private(set) var notice: String?
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var isRefreshing = false
    /// The cache read failed, so every row shows its last observation.
    @Published private(set) var cacheReadFailed = false
    /// Providers whose most recent refresh request failed.
    @Published private(set) var failedProviders: Set<UsageProvider> = []
    @Published private(set) var claudeUsageFailures: [String: ClaudeUsageIssue] = [:]
    @Published private(set) var orcaExecutable: String
    @Published private var openingCLI: Set<String> = []
    @Published private var cliErrors: [String: String] = [:]

    private static let hiddenPreference = "hiddenAccountIDs"
    private static let knownClaudeAccountsPreference = "knownClaudeUsageAccounts"
    private let preferences: UserDefaults
    @Published private var hiddenIDs: Set<String>
    private var allRows: [AccountRow] = []
    private var cliUsage: [String: UsageSnapshot] = [:]
    private let terminalWindows = ClaudeTerminalWindows()

    var hiddenAccounts: [AccountRow] { allRows.filter { hiddenIDs.contains($0.preferenceID) } }
    var hasHiddenAccounts: Bool { !hiddenIDs.isEmpty }
    /// Orca refreshes a whole provider, so a provider with hidden accounts is read from the cache only.
    var pausedProviders: Set<UsageProvider> { Set(hiddenIDs.map(AccountRow.provider(forPreferenceID:))) }
    var allProvidersPaused: Bool { pausedProviders.count == UsageProvider.allCases.count }

    var refreshButtonTitle: String {
        if readClaudeUsage != nil { return "사용량 다시 조회" }
        return allProvidersPaused ? "캐시 다시 읽기" : "Orca에서 새로 조회"
    }

    var partialRefreshScope: String? {
        let paused = pausedProviders
        if readClaudeUsage != nil, paused.contains(.claude) {
            return "Claude는 표시 중인 계정만 CLI로 조회합니다."
        }
        guard !paused.isEmpty, paused.count < UsageProvider.allCases.count else { return nil }
        let activeNames = UsageProvider.allCases.filter { !paused.contains($0) }.map(\.title).joined(separator: ", ")
        let pausedNames = UsageProvider.allCases.filter { paused.contains($0) }.map(\.title).joined(separator: ", ")
        return "\(activeNames) 새로 조회 · \(pausedNames) 캐시만 읽기"
    }

    var refreshButtonHelp: String {
        let paused = UsageProvider.allCases.filter { pausedProviders.contains($0) }
        let active = UsageProvider.allCases.filter { !pausedProviders.contains($0) }
        let request = active.isEmpty ? nil : "Orca에 \(active.map(\.title).joined(separator: ", ")) 사용량 갱신을 요청합니다."
        let cache = paused.isEmpty ? nil : "Orca에서는 \(paused.map(\.title).joined(separator: ", ")) 캐시만 읽습니다."
        let cli = readClaudeUsage == nil ? nil : "Claude 사용량이 부족하면 표시 중인 계정의 공식 CLI에서 확인합니다."
        return [request, cache, cli].compactMap { $0 }.joined(separator: " ")
    }
    var hiddenAccountCount: Int { hiddenIDs.count }

    private enum RefreshTrigger {
        case launch, periodic, manual
    }

    private let readSnapshot: SnapshotReader
    private let requestSnapshot: SnapshotRequester
    private let readClaudeUsage: ClaudeUsageReader?
    private let now: () -> Date
    private var polling: Task<Void, Never>?
    private var currentClaudeProbe: (id: String, task: Task<UsageSnapshot, Error>)?
    private var isShuttingDown = false
    private var lastRequestAt: Date?
    private var lastClaudeCLIRequestAt: Date?
    private let requestInterval: TimeInterval = 300

    /// Orca's selected Claude account, which the overview summarizes.
    var selectedAccount: AccountRow? { rows.first { $0.isSelected && $0.provider == .claude } }

    /// Visible rows grouped by provider; `index` keeps each row's color stable across sections.
    var providerSections: [ProviderSection] {
        var sections: [ProviderSection] = []
        for provider in UsageProvider.allCases {
            var entries: [ProviderSection.Entry] = []
            for (index, row) in rows.enumerated() where row.provider == provider {
                entries.append(ProviderSection.Entry(index: index, row: row))
            }
            if !entries.isEmpty { sections.append(ProviderSection(provider: provider, entries: entries)) }
        }
        return sections
    }

    /// Whether a row's values are a previous observation that still needs confirming.
    func isCached(_ row: AccountRow, at date: Date) -> Bool {
        row.quotaNeedsRefresh(at: date) || (!row.usesClaudeCLI && (cacheReadFailed || failedProviders.contains(row.provider)))
    }

    init(orcaExecutable: String? = nil, preferences: UserDefaults = .standard,
         readSnapshot: @escaping SnapshotReader = { path in
             try await OrcaLocalRPCClient(orcaExecutable: URL(fileURLWithPath: path)).readCachedSnapshot()
         },
         requestSnapshot: @escaping SnapshotRequester = { path, provider in
             try await OrcaLocalRPCClient(orcaExecutable: URL(fileURLWithPath: path)).refreshSnapshot(provider: provider)
         },
         readClaudeUsage: ClaudeUsageReader? = nil,
         now: @escaping () -> Date = { .now }) {
        self.preferences = preferences
        self.hiddenIDs = Set(preferences.stringArray(forKey: Self.hiddenPreference) ?? [])
        self.orcaExecutable = orcaExecutable ?? preferences.string(forKey: "orcaExecutable") ?? ""
        self.readSnapshot = readSnapshot
        self.requestSnapshot = requestSnapshot
        self.readClaudeUsage = readClaudeUsage
        self.now = now
    }

    func start() {
        guard polling == nil, !isShuttingDown else { return }
        polling = Task { [weak self] in
            await self?.refreshAutomatically(onLaunch: true)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
                await self?.refreshAutomatically()
            }
        }
    }

    func shutdown() {
        isShuttingDown = true
        polling?.cancel()
        currentClaudeProbe?.task.cancel()
        polling = nil
        terminalWindows.closeAll()
    }

    func saveOrcaExecutable(_ path: String) async {
        guard !isRefreshing else { return }
        let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        orcaExecutable = value
        preferences.set(value, forKey: "orcaExecutable")
        allRows = []
        rows = []
        lastCheckedAt = nil
        lastRequestAt = nil
        lastClaudeCLIRequestAt = nil
        await refreshAutomatically(onLaunch: true)
    }

    func refreshAutomatically(onLaunch: Bool = false) async {
        await update(trigger: onLaunch ? .launch : .periodic)
    }

    func requestOrcaRefresh() async {
        await update(trigger: .manual)
    }

    func setAccountHidden(_ row: AccountRow, hidden: Bool) {
        if hidden {
            hiddenIDs.insert(row.preferenceID)
            if currentClaudeProbe?.id == row.preferenceID { currentClaudeProbe?.task.cancel() }
        } else { hiddenIDs.remove(row.preferenceID) }
        persistAccountVisibility()
    }

    func restoreAllHiddenAccounts() {
        hiddenIDs.removeAll()
        persistAccountVisibility()
    }

    private func persistAccountVisibility() {
        preferences.set(hiddenIDs.sorted(), forKey: Self.hiddenPreference)
        updateVisibleRows()
    }

    func isOpeningCLI(_ id: String) -> Bool { openingCLI.contains(id) }
    func cliError(for id: String) -> String? { cliErrors[id] }

    func needsClaudeUsageSetup(_ row: AccountRow) -> Bool {
        !hiddenIDs.contains(row.preferenceID) && claudeUsageFailures[row.id]?.needsWorkspaceSetup == true
    }

    func openCLI(_ row: AccountRow, usageSetup: Bool = false) async {
        guard !isShuttingDown, row.canOpenCLI, let email = row.chromeEmail,
              !usageSetup || (!isRefreshing && needsClaudeUsageSetup(row)),
              rows.contains(where: { $0.id == row.id && $0.chromeEmail == email }),
              openingCLI.insert(row.id).inserted else { return }
        cliErrors.removeValue(forKey: row.id)
        defer { openingCLI.remove(row.id) }

        let executable = resolvedOrcaExecutable
        guard !executable.isEmpty else {
            cliErrors[row.id] = "Orca를 실행한 뒤 CLI를 열어 주세요."
            return
        }
        let configDirectory: URL
        do {
            if let accountID = row.orcaAccountID {
                let orca = OrcaLocalRPCClient(orcaExecutable: URL(fileURLWithPath: executable))
                configDirectory = try await orca.verifiedClaudeConfigDirectory(accountID: accountID, expectedEmail: email)
            } else {
                configDirectory = try await ClaudeTerminalConfiguration.verifiedSystemConfigDirectory(expectedEmail: email)
            }
        } catch {
            if !Task.isCancelled {
                cliErrors[row.id] = row.id == "system"
                    ? "기본 Claude CLI에서 이 계정의 로그인을 확인할 수 없습니다."
                    : "Orca에서 이 계정의 CLI 프로필을 확인할 수 없습니다."
            }
            return
        }
        guard !isShuttingDown, !Task.isCancelled, executable == resolvedOrcaExecutable,
              rows.contains(where: { $0.id == row.id && $0.chromeEmail == email }) else { return }
        do {
            try terminalWindows.open(id: row.id + "\u{0}" + email.lowercased(),
                                     title: row.name, configDirectory: configDirectory, usageSetup: usageSetup)
        } catch {
            cliErrors[row.id] = (error as? LocalizedError)?.errorDescription ?? "Claude CLI를 열지 못했습니다."
        }
    }

    private var resolvedOrcaExecutable: String {
        OrcaInstallationDiscovery.detect(preferredExecutable: orcaExecutable)?.executable ?? orcaExecutable
    }

    private func update(trigger: RefreshTrigger) async {
        guard !isRefreshing, !isShuttingDown else { return }
        let pausedAtStart = pausedProviders
        isRefreshing = true
        defer { isRefreshing = false }

        await updateOrca(trigger: trigger, pausedAtStart: pausedAtStart)
        await updateClaudeFromCLI(trigger: trigger, claudeWasPaused: pausedAtStart.contains(.claude))
    }

    private func updateOrca(trigger: RefreshTrigger, pausedAtStart: Set<UsageProvider>) async {
        let executable = resolvedOrcaExecutable
        guard !executable.isEmpty else {
            cacheReadFailed = true
            notice = "Orca를 설치하고 실행한 뒤 사용량을 확인하세요."
            return
        }

        if trigger != .manual || !pausedAtStart.isEmpty {
            do {
                let snapshot = try await readSnapshot(executable)
                guard !Task.isCancelled else { return }
                cacheReadFailed = false
                apply(snapshot)
            } catch {
                guard !Task.isCancelled else { return }
                cacheReadFailed = true
                notice = "Orca 캐시를 읽을 수 없습니다. 이전 Orca 값을 표시합니다."
                return
            }
        }

        // Orca refreshes the entire provider, including accounts hidden here.
        let paused = pausedAtStart.union(pausedProviders)
        let active = UsageProvider.allCases.filter { !paused.contains($0) }
        guard !active.isEmpty, !isShuttingDown, !Task.isCancelled else { return }
        let updatedAt = now()
        let elapsed = lastRequestAt.map { updatedAt.timeIntervalSince($0) }
        let canRequest = elapsed.map { $0 < 0 || $0 >= requestInterval } ?? true
        let stale = Set(rows.filter { !$0.needsSignIn && $0.quotaNeedsRefresh(at: updatedAt) }.map(\.provider)).subtracting(paused)
        let needsUpdate = allRows.isEmpty || !stale.isEmpty
        guard trigger == .manual || (canRequest && (trigger == .launch || needsUpdate)) else { return }
        lastRequestAt = updatedAt

        // Launch and manual requests cover every provider; periodic ones only the providers with stale rows.
        let providers = trigger == .periodic && !allRows.isEmpty
            ? active.filter { stale.contains($0) || failedProviders.contains($0) }
            : active
        for provider in providers {
            guard !pausedProviders.contains(provider), !isShuttingDown else { continue }
            do {
                let snapshot = try await requestSnapshot(executable, provider)
                guard !Task.isCancelled else { return }
                failedProviders.remove(provider)
                cacheReadFailed = false
                apply(snapshot)
            } catch {
                guard !Task.isCancelled else { return }
                failedProviders.insert(provider)
            }
        }
        if !failedProviders.isEmpty {
            let names = UsageProvider.allCases.filter { failedProviders.contains($0) }.map(\.title).joined(separator: ", ")
            notice = "Orca에서 \(names) 새 사용량을 받아오지 못했습니다. 해당 값은 마지막 관측입니다."
        }
    }

    private func updateClaudeFromCLI(trigger: RefreshTrigger, claudeWasPaused: Bool) async {
        guard let readClaudeUsage, !isShuttingDown, !Task.isCancelled else { return }
        let date = now()
        if trigger != .manual, let lastClaudeCLIRequestAt,
           date >= lastClaudeCLIRequestAt, date.timeIntervalSince(lastClaudeCLIRequestAt) < requestInterval { return }

        if !allRows.contains(where: { $0.provider == .claude }),
           cacheReadFailed || failedProviders.contains(.claude),
           let saved = preferences.data(forKey: Self.knownClaudeAccountsPreference),
           let accounts = try? JSONDecoder().decode([ClaudeUsageAccount].self, from: saved) {
            allRows.insert(contentsOf: accounts.map(\.row), at: 0)
            updateVisibleRows()
        }

        let force = trigger == .manual && (claudeWasPaused || pausedProviders.contains(.claude))
        let candidates = rows.filter { $0.provider == .claude && (force || isCached($0, at: date)) }
        var failed = false
        for row in candidates {
            guard !isShuttingDown, !Task.isCancelled else { return }
            guard !hiddenIDs.contains(row.preferenceID), let account = ClaudeUsageAccount(row: row) else { continue }
            lastClaudeCLIRequestAt = date
            let task = Task { try await readClaudeUsage(account) }
            currentClaudeProbe = (row.preferenceID, task)
            defer { currentClaudeProbe = nil }
            do {
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                guard !isShuttingDown, !Task.isCancelled else { return }
                guard !hiddenIDs.contains(row.preferenceID) else { continue }
                guard result.error == nil, !result.windows.isEmpty,
                      result.email?.caseInsensitiveCompare(account.email) == .orderedSame else {
                    claudeUsageFailures[row.id] = ClaudeUsageIssue(
                        message: "Claude CLI 사용량을 이 계정과 일치하는 값으로 확인하지 못했습니다.", needsWorkspaceSetup: false)
                    failed = true
                    continue
                }
                claudeUsageFailures.removeValue(forKey: row.id)
                cliUsage[row.id] = UsageSnapshot(windows: result.windows, observedAt: result.observedAt,
                                                 source: "Claude CLI /usage", email: result.email,
                                                 planType: result.planType ?? row.usage?.planType)
                updateVisibleRows()
            } catch {
                guard !Task.isCancelled else { return }
                guard !hiddenIDs.contains(row.preferenceID) else { continue }
                let cliError = error as? ClaudeCLIUsageError
                claudeUsageFailures[row.id] = ClaudeUsageIssue(
                    message: cliError?.errorDescription ?? "Claude CLI 또는 이 계정의 로컬 프로필을 확인하지 못했습니다.",
                    needsWorkspaceSetup: cliError == .setupRequired)
                failed = true
            }
        }
        if failed {
            let detail = "일부 Claude 계정의 CLI 사용량을 확인하지 못했습니다. 계정 행을 펼치면 이유를 볼 수 있습니다."
            notice = [notice, detail].compactMap { $0 }.joined(separator: "\n")
        }
    }

    private func apply(_ snapshot: OrcaSnapshot) {
        allRows = snapshot.providers.flatMap(rows(for:))
        let date = now()
        if !failedProviders.contains(.claude) {
            for row in allRows where row.provider == .claude && !row.quotaNeedsRefresh(at: date) {
                claudeUsageFailures.removeValue(forKey: row.id)
            }
        }
        if readClaudeUsage != nil, let data = try? JSONEncoder().encode(allRows.compactMap(ClaudeUsageAccount.init(row:))) {
            preferences.set(data, forKey: Self.knownClaudeAccountsPreference)
        }
        lastCheckedAt = date
        if allRows.isEmpty {
            notice = "Orca에 표시할 Claude·Codex·Antigravity 계정이나 사용량이 없습니다."
        } else if failedProviders.isEmpty {
            notice = nil
        }
        updateVisibleRows()
    }

    private func rows(for group: ProviderAccounts) -> [AccountRow] {
        let provider = group.provider
        var result = group.accounts.filter { $0.runtime == "host" }.enumerated().map { index, account in
            let email = account.email.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = account.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = !email.isEmpty ? email : (label?.isEmpty == false ? label! : "\(provider.title) 계정 \(index + 1)")
            return AccountRow(id: AccountRow.managedID(provider, account.id), provider: provider,
                              name: name,
                              chromeEmail: email.isEmpty ? nil : email,
                              orcaAccountID: account.id,
                              needsSignIn: account.needsSignIn, usage: group.usageByAccountID[account.id],
                              isSelected: group.selectedAccountID == account.id)
        }
        if let systemUsage = group.systemUsage {
            let email = systemUsage.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            result.insert(AccountRow(id: AccountRow.systemID(provider), provider: provider,
                                     name: email.isEmpty ? "\(provider.title) 기본 계정" : email,
                                     chromeEmail: email.isEmpty ? nil : email, orcaAccountID: nil,
                                     needsSignIn: false, usage: systemUsage,
                                     isSelected: group.selectedAccountID == nil), at: 0)
        }
        return result
    }

    private func updateVisibleRows() {
        let visible = allRows.filter { !hiddenIDs.contains($0.preferenceID) }
        let labels: [(row: AccountRow, name: String, domain: String?)] = visible.map { row in
            guard let email = row.chromeEmail, let separator = email.lastIndex(of: "@"),
                  separator != email.startIndex else { return (row, row.name, nil) }
            let domain = String(email[email.index(after: separator)...]).lowercased()
            return (row, String(email[..<separator]), domain.isEmpty ? nil : domain)
        }
        // Short names only need to stay distinct within one provider's section.
        let domainCounts = Dictionary(grouping: labels.compactMap { label in label.domain.map { "\(label.row.provider.rawValue)|\($0)" } }, by: { $0 }).mapValues(\.count)
        let nameCounts = Dictionary(grouping: labels, by: { "\($0.row.provider.rawValue)|\($0.name.lowercased())" }).mapValues(\.count)
        rows = labels.map { label in
            var row = label.row
            if let fallback = cliUsage[row.id], !row.needsSignIn,
               let email = row.chromeEmail, fallback.email?.caseInsensitiveCompare(email) == .orderedSame,
               row.usage == nil || row.usage?.error != nil || fallback.observedAt > (row.usage?.observedAt ?? .distantPast) {
                row.usage = fallback
            }
            if let domain = label.domain,
               domain == "gmail.com" || domainCounts["\(row.provider.rawValue)|\(domain)", default: 0] > 1,
               nameCounts["\(row.provider.rawValue)|\(label.name.lowercased())"] == 1 {
                row.shortName = label.name
            }
            return row
        }
    }
}
