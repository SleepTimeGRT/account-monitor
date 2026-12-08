import Combine
import Foundation
import MonitorCore

struct AccountRow: Identifiable {
    let id: String
    let name: String
    let chromeEmail: String?
    let orcaAccountID: String?
    var shortName: String? = nil
    var compactName: String { shortName ?? name }
    var canOpenCLI: Bool { chromeEmail != nil && (orcaAccountID != nil || id == "system") }
    let needsSignIn: Bool
    let usage: UsageSnapshot?
    let isSelected: Bool

    var preferenceID: String {
        if id == "system", let chromeEmail { return "system:" + chromeEmail.lowercased() }
        return id
    }

    var status: String {
        if needsSignIn { return "Orca에서 로그인 필요" }
        return usage == nil ? "사용량 확인 불가" : "Orca 캐시"
    }

    func quotaNeedsRefresh(at date: Date) -> Bool {
        guard let usage else { return true }
        return usage.error != nil || usage.windows.isEmpty || usage.isStale(at: date)
    }
}

@MainActor
final class MonitorModel: ObservableObject {
    typealias SnapshotReader = @Sendable (String) async throws -> OrcaSnapshot

    @Published private(set) var rows: [AccountRow] = []
    @Published private(set) var notice: String?
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var isRefreshing = false
    @Published private(set) var orcaExecutable: String
    @Published private var openingCLI: Set<String> = []
    @Published private var cliErrors: [String: String] = [:]

    private static let hiddenPreference = "hiddenAccountIDs"
    private let preferences: UserDefaults
    @Published private var hiddenIDs: Set<String>
    private var allRows: [AccountRow] = []
    private let terminalWindows = ClaudeTerminalWindows()

    var hiddenAccounts: [AccountRow] { allRows.filter { hiddenIDs.contains($0.preferenceID) } }
    var hasHiddenAccounts: Bool { !hiddenIDs.isEmpty }
    var hiddenAccountCount: Int { hiddenIDs.count }

    private enum RefreshTrigger {
        case launch, periodic, manual
    }

    private let readSnapshot: SnapshotReader
    private let requestSnapshot: SnapshotReader
    private let now: () -> Date
    private var polling: Task<Void, Never>?
    private var isShuttingDown = false
    private var lastRequestAt: Date?
    private let requestInterval: TimeInterval = 300

    var selectedAccount: AccountRow? { rows.first(where: \.isSelected) }

    init(orcaExecutable: String? = nil, preferences: UserDefaults = .standard,
         readSnapshot: @escaping SnapshotReader = { path in
             try await OrcaLocalRPCClient(orcaExecutable: URL(fileURLWithPath: path)).readCachedSnapshot()
         },
         requestSnapshot: @escaping SnapshotReader = { path in
             try await OrcaLocalRPCClient(orcaExecutable: URL(fileURLWithPath: path)).refreshClaudeSnapshot()
         },
         now: @escaping () -> Date = { .now }) {
        self.preferences = preferences
        self.hiddenIDs = Set(preferences.stringArray(forKey: Self.hiddenPreference) ?? [])
        self.orcaExecutable = orcaExecutable ?? preferences.string(forKey: "orcaExecutable") ?? ""
        self.readSnapshot = readSnapshot
        self.requestSnapshot = requestSnapshot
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
        await refreshAutomatically(onLaunch: true)
    }

    func refreshAutomatically(onLaunch: Bool = false) async {
        await update(trigger: onLaunch ? .launch : .periodic)
    }

    func requestOrcaRefresh() async {
        await update(trigger: .manual)
    }

    func setAccountHidden(_ row: AccountRow, hidden: Bool) {
        if hidden { hiddenIDs.insert(row.preferenceID) }
        else { hiddenIDs.remove(row.preferenceID) }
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

    func openCLI(_ row: AccountRow) async {
        guard !isShuttingDown, row.canOpenCLI, let email = row.chromeEmail,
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
                                     title: row.name, configDirectory: configDirectory)
        } catch {
            cliErrors[row.id] = (error as? LocalizedError)?.errorDescription ?? "Claude CLI를 열지 못했습니다."
        }
    }

    private var resolvedOrcaExecutable: String {
        OrcaInstallationDiscovery.detect(preferredExecutable: orcaExecutable)?.executable ?? orcaExecutable
    }

    private func update(trigger: RefreshTrigger) async {
        guard !isRefreshing, !isShuttingDown else { return }
        let cacheOnlyAtStart = hasHiddenAccounts
        isRefreshing = true
        defer { isRefreshing = false }

        let executable = resolvedOrcaExecutable
        guard !executable.isEmpty else {
            notice = "Orca를 설치하고 실행한 뒤 사용량을 확인하세요."
            return
        }

        if trigger != .manual || cacheOnlyAtStart {
            do {
                let snapshot = try await readSnapshot(executable)
                guard !Task.isCancelled else { return }
                apply(snapshot)
            } catch {
                guard !Task.isCancelled else { return }
                notice = "Orca 캐시를 읽을 수 없습니다. 이전 값은 마지막 관측입니다."
                return
            }
        }

        // Orca refreshes the entire provider, including accounts hidden here.
        guard !cacheOnlyAtStart, !hasHiddenAccounts, !isShuttingDown, !Task.isCancelled else { return }
        let updatedAt = now()
        let elapsed = lastRequestAt.map { updatedAt.timeIntervalSince($0) }
        let canRequest = elapsed.map { $0 < 0 || $0 >= requestInterval } ?? true
        let needsUpdate = allRows.isEmpty || rows.contains { !$0.needsSignIn && $0.quotaNeedsRefresh(at: updatedAt) }
        guard trigger == .manual || (canRequest && (trigger == .launch || needsUpdate)) else { return }
        lastRequestAt = updatedAt

        do {
            let snapshot = try await requestSnapshot(executable)
            guard !Task.isCancelled else { return }
            apply(snapshot)
        } catch {
            guard !Task.isCancelled else { return }
            notice = "Orca에서 새 사용량을 받아오지 못했습니다. 이전 값은 마지막 관측입니다."
        }
    }

    private func apply(_ snapshot: OrcaSnapshot) {
        allRows = snapshot.accounts.filter { $0.runtime == "host" }.enumerated().map { index, account in
            let email = account.email.trimmingCharacters(in: .whitespacesAndNewlines)
            return AccountRow(id: "managed:\(account.id)",
                              name: email.isEmpty ? "계정 \(index + 1)" : email,
                              chromeEmail: email.isEmpty ? nil : email,
                              orcaAccountID: account.id,
                              needsSignIn: account.needsSignIn, usage: snapshot.usageByAccountID[account.id],
                              isSelected: snapshot.selectedAccountID == account.id)
        }
        if let systemUsage = snapshot.systemUsage {
            let email = systemUsage.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            allRows.insert(AccountRow(id: "system", name: email.isEmpty ? "시스템 기본 계정" : email,
                                      chromeEmail: email.isEmpty ? nil : email, orcaAccountID: nil,
                                      needsSignIn: false, usage: systemUsage, isSelected: true), at: 0)
        }
        lastCheckedAt = now()
        notice = allRows.isEmpty ? "Orca에 표시할 Claude 계정이나 사용량이 없습니다." : nil
        updateVisibleRows()
    }

    private func updateVisibleRows() {
        let visible = allRows.filter { !hiddenIDs.contains($0.preferenceID) }
        let labels: [(row: AccountRow, name: String, domain: String?)] = visible.map { row in
            guard let email = row.chromeEmail, let separator = email.lastIndex(of: "@"),
                  separator != email.startIndex else { return (row, row.name, nil) }
            let domain = String(email[email.index(after: separator)...]).lowercased()
            return (row, String(email[..<separator]), domain.isEmpty ? nil : domain)
        }
        let domainCounts = Dictionary(grouping: labels.compactMap(\.domain), by: { $0 }).mapValues(\.count)
        let nameCounts = Dictionary(grouping: labels, by: { $0.name.lowercased() }).mapValues(\.count)
        rows = labels.map { label in
            var row = label.row
            if let domain = label.domain, domainCounts[domain, default: 0] > 1,
               nameCounts[label.name.lowercased()] == 1 {
                row.shortName = label.name
            }
            return row
        }
    }
}
