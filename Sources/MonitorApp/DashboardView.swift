import MonitorCore
import SwiftUI

struct DashboardAccountDetails: View {
    @ObservedObject var model: MonitorModel
    let row: AccountRow
    let referenceDate: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(row.name).fontWeight(.semibold).textSelection(.enabled)
            Text(row.status)
            if let usage = row.usage {
                if usage.observedAt.timeIntervalSince1970 > 0 {
                    Text("마지막 관측 · \(DashboardWeeklyReset.label(usage.observedAt)) KST")
                }
                if let credits = usage.resetCredits {
                    Text(["리셋권 \(credits.availableCount)장", ResetCreditsLabel.expiry(credits, now: referenceDate).map { "다음 \($0)" }]
                        .compactMap { $0 }.joined(separator: " · "))
                }
                ForEach(usage.windows.filter { !DashboardQuota.comparisonIDs.contains($0.id) }) { window in
                    HStack {
                        Text(window.title)
                        Spacer()
                        Text(DashboardQuota.remainingPercent(window)).monospacedDigit()
                        if let reset = QuotaResetLabel.text(for: window, observedAt: usage.observedAt, now: referenceDate) {
                            Text(reset)
                        }
                    }
                }
            }
            AccountActionsView(model: model, row: row)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct AccountActionsView: View {
    @ObservedObject var model: MonitorModel
    let row: AccountRow

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let issue = model.claudeUsageFailures[row.id] {
                Text(issue.message).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                if row.canOpenChrome, let email = row.chromeEmail {
                    ChromeProfileButton(accountID: row.id, email: email, provider: row.provider).id(email)
                }
                if row.canOpenCLI {
                    Button {
                        Task { await model.openCLI(row) }
                    } label: {
                        Label(model.isOpeningCLI(row.id) ? "CLI 여는 중…" : "CLI 열기", systemImage: "terminal")
                    }
                    .disabled(model.isOpeningCLI(row.id))
                    if model.needsClaudeUsageSetup(row) {
                        Button {
                            Task { await model.openCLI(row, usageSetup: true) }
                        } label: {
                            Label("사용량 조회 설정", systemImage: "checkmark.shield")
                        }
                        .disabled(model.isOpeningCLI(row.id) || model.isRefreshing)
                    }
                }
                Spacer(minLength: 0)
                Button {
                    model.setAccountHidden(row, hidden: true)
                } label: {
                    Label("계정 숨기기", systemImage: "eye.slash")
                }
            }
            .buttonStyle(.borderless)

            if let error = model.cliError(for: row.id) {
                Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
    }
}
