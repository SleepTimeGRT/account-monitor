import AppKit
import MonitorCore
import SwiftUI

struct MenuSummaryView: View {
    @ObservedObject var model: MonitorModel
    let referenceDate: Date

    @Environment(\.openWindow) private var openWindow
    @State private var expandedAccount: String?
    @State private var comparisonHeight: CGFloat?

    private let accountWidth: CGFloat = 110
    private let columnSpacing: CGFloat = 12

    var body: some View {
        let now = max(referenceDate, Date.now)

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("남은 한도").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if model.isRefreshing { ProgressView().controlSize(.small).accessibilityLabel("계정 확인 중") }
                Text("계정 \(model.rows.count)개")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }

            ScrollView {
                comparison(now: now)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if height > 0 { comparisonHeight = height }
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(comparisonHeight ?? CGFloat(model.rows.count) * 44 + 23, 390))

            Button("계정 창 열기") {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.borderedProminent).frame(maxWidth: .infinity)

            HStack {
                Button(model.refreshButtonTitle) {
                    Task { await model.requestOrcaRefresh() }
                }
                .disabled(model.isRefreshing)
                .help(model.refreshButtonHelp)
                Spacer()
                Button("종료") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless).font(.caption)
            if let scope = model.partialRefreshScope {
                Text(scope).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 400)
    }

    private func comparison(now: Date) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: columnSpacing) {
                Text("계정").frame(width: accountWidth, alignment: .leading)
                ForEach(["5시간", "주간 전체", "Fable"], id: \.self) {
                    Text($0).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.bottom, 6)
            Divider()

            ForEach(Array(model.providerSections.enumerated()), id: \.element.id) { sectionIndex, section in
                if sectionIndex > 0 {
                    Divider().padding(.top, 4)
                }
                Text(section.provider.title)
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8).padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
                ForEach(section.entries) { entry in
                    let row = entry.row
                    let color = QuotaMeterTrack.accountColor(entry.index)
                    let cached = model.isCached(row, at: now)
                    let fiveHour = PrimaryQuota.fiveHour.window(in: row.usage)
                    let weekly = PrimaryQuota.weekly.window(in: row.usage)
                    let fable = DashboardQuota.fable(in: row.usage)
                    let isExpanded = expandedAccount == row.id

                    HStack(spacing: columnSpacing) {
                        accountButton(row, color: color, cached: cached, isExpanded: isExpanded)
                            .frame(width: accountWidth, alignment: .leading)
                        MenuQuotaCell(title: "5시간", window: fiveHour, color: color, cached: cached,
                                      absent: DashboardQuota.absentText("session", row: row))
                        MenuQuotaCell(title: "주간 전체", window: weekly, color: color, cached: cached,
                                      absent: DashboardQuota.absentText("weekly", row: row))
                        MenuQuotaCell(title: "주간 Fable", window: fable, color: color, cached: cached,
                                      absent: DashboardQuota.absentText("fableWeekly", row: row))
                    }
                    .padding(.vertical, 7)

                    if isExpanded {
                        accountDetails(row, quotas: [(fiveHour, "5시간"), (weekly, "주간 전체"), (fable, "주간 Fable")], now: now)
                            .padding(.bottom, 8)
                    }
                }
            }
        }
    }

    private func accountButton(_ row: AccountRow, color: Color, cached: Bool, isExpanded: Bool) -> some View {
        Button {
            expandedAccount = isExpanded ? nil : row.id
        } label: {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.compactName).font(.callout.weight(.semibold)).lineLimit(1)
                    let status = [row.usage?.planLabel(for: row.provider), row.isSelected ? "Orca 선택" : nil,
                                  row.needsSignIn ? "로그인 필요" : nil,
                                  row.usesClaudeCLI ? "CLI 조회" : nil,
                                  cached && row.usage != nil ? "이전 관측" : nil]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !status.isEmpty {
                        Text(status).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let credits = row.usage?.resetCredits {
                        Label("리셋권 \(credits.availableCount)", systemImage: "arrow.counterclockwise.circle")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(credits.availableCount > 0 ? Color.accentColor : .secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .font(.caption2)
            .frame(minHeight: 29)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isExpanded ? "계정 상세 접기" : "리셋 시각과 계정 상태 보기")
        .help(isExpanded ? "계정 상세 접기" : "계정 상세 펼치기")
    }

    private func accountDetails(_ row: AccountRow, quotas: [(QuotaWindow?, String)], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(row.name).fontWeight(.semibold).textSelection(.enabled)
            Text(row.status)
            AccountActionsView(model: model, row: row)
            if let usage = row.usage {
                ForEach(quotas.indices, id: \.self) { index in
                    let (window, title) = quotas[index]
                    if let window, let reset = QuotaResetLabel.countdown(for: window, observedAt: usage.observedAt, now: now) {
                        Text("\(title) 리셋 · \(reset)")
                    }
                }
                if let credits = usage.resetCredits {
                    Text(["리셋권 \(credits.availableCount)장", ResetCreditsLabel.expiry(credits, now: now).map { "다음 \($0)" }]
                        .compactMap { $0 }.joined(separator: " · "))
                }
                if usage.observedAt.timeIntervalSince1970 > 0 {
                    Text("마지막 관측 · \(DashboardWeeklyReset.label(usage.observedAt)) KST")
                }
            }
        }
        .font(.caption2).foregroundStyle(.secondary)
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct MenuQuotaCell: View {
    let title: String
    let window: QuotaWindow?
    let color: Color
    let cached: Bool
    var absent = "확인 불가"

    var body: some View {
        Group {
            if let window {
                VStack(alignment: .leading, spacing: 4) {
                    Text(DashboardQuota.remainingPercent(window))
                        .font(.callout.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(window.remainingPercent <= 5 ? .red : (cached ? .secondary : .primary))
                    QuotaMeterTrack(remainingPercent: window.remainingPercent,
                                    color: color.opacity(cached ? 0.35 : 1), height: 5)
                }
            } else {
                Text(absent).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(window.map(DashboardQuota.remainingPercent) ?? absent)")
    }
}
