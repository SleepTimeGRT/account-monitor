import Combine
import Foundation
import MonitorCore

struct AccountRow: Identifiable {
    let id: String
    let name: String
    let chromeEmail: String?
    let needsSignIn: Bool
    let usage: UsageSnapshot?
    let isSelected: Bool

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

    private enum RefreshTrigger {
        case launch, periodic, manual
    }

    private let readSnapshot: SnapshotReader
    private let requestSnapshot: SnapshotReader
    private let now: () -> Date
    private var polling: Task<Void, Never>?
    private var lastRequestAt: Date?
    private let requestInterval: TimeInterval = 300

    var selectedAccount: AccountRow? { rows.first(where: \.isSelected) }

    init(orcaExecutable: String? = nil,
         readSnapshot: @escaping SnapshotReader = { path in
             try await OrcaLocalRPCClient(orcaExecutable: URL(fileURLWithPath: path)).readCachedSnapshot()
         },
         requestSnapshot: @escaping SnapshotReader = { path in
             try await OrcaLocalRPCClient(orcaExecutable: URL(fileURLWithPath: path)).refreshClaudeSnapshot()
         },
         now: @escaping () -> Date = { .now }) {
        self.orcaExecutable = orcaExecutable ?? UserDefaults.standard.string(forKey: "orcaExecutable") ?? ""
        self.readSnapshot = readSnapshot
        self.requestSnapshot = requestSnapshot
        self.now = now
    }

    func start() {
        guard polling == nil else { return }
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
        polling?.cancel()
        polling = nil
    }

    func saveOrcaExecutable(_ path: String) async {
        guard !isRefreshing else { return }
        let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        orcaExecutable = value
        UserDefaults.standard.set(value, forKey: "orcaExecutable")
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

    private func update(trigger: RefreshTrigger) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let preferred = orcaExecutable
        let executable = OrcaInstallationDiscovery.detect(preferredExecutable: preferred)?.executable ?? preferred
        guard !executable.isEmpty else {
            notice = "Orca를 설치하고 실행한 뒤 사용량을 확인하세요."
            return
        }

        if trigger != .manual {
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

        let updatedAt = now()
        let elapsed = lastRequestAt.map { updatedAt.timeIntervalSince($0) }
        let canRequest = elapsed.map { $0 < 0 || $0 >= requestInterval } ?? true
        let needsUpdate = rows.isEmpty || rows.contains { !$0.needsSignIn && $0.quotaNeedsRefresh(at: updatedAt) }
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
        rows = snapshot.accounts.filter { $0.runtime == "host" }.enumerated().map { index, account in
            let email = account.email.trimmingCharacters(in: .whitespacesAndNewlines)
            return AccountRow(id: "managed:\(account.id)",
                              name: email.isEmpty ? "계정 \(index + 1)" : email,
                              chromeEmail: email.isEmpty ? nil : email,
                              needsSignIn: account.needsSignIn, usage: snapshot.usageByAccountID[account.id],
                              isSelected: snapshot.selectedAccountID == account.id)
        }
        if let systemUsage = snapshot.systemUsage {
            let email = systemUsage.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            rows.insert(AccountRow(id: "system", name: email.isEmpty ? "시스템 기본 계정" : email,
                                   chromeEmail: email.isEmpty ? nil : email,
                                   needsSignIn: false, usage: systemUsage, isSelected: true), at: 0)
        }
        lastCheckedAt = now()
        notice = rows.isEmpty ? "Orca에 표시할 Claude 계정이나 사용량이 없습니다." : nil
    }
}
