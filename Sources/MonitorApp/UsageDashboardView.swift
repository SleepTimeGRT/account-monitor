import MonitorCore
import SwiftUI

struct DashboardView: View {
    @ObservedObject var model: MonitorModel
    let referenceDate: Date

    @State private var expandedAccount: String?

    private let accountWidth: CGFloat = 192
    private let columnSpacing: CGFloat = 24
    private let resetCreditWidth: CGFloat = 104

    var body: some View {
        // An account refresh can finish between timeline ticks.
        let now = max(referenceDate, Date.now)
        let selected = model.selectedAccount
        let markers = ResetTimelineMarker.markers(for: model.rows, now: now) { model.isCached($0, at: now) }
        let nextOverall = markers.first { $0.kind == .overall }
            .map { (name: $0.title, date: $0.date, observedAt: $0.isPrevious ? $0.observedAt : nil) }

        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    overview(selected: selected, next: nextOverall, now: now)
                    if let notice = model.notice {
                        HStack(alignment: .top) {
                            Label(notice, systemImage: "info.circle").font(.callout)
                            Spacer()
                        }
                        .padding(12)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                    comparison(selectedID: selected?.id, now: now)
                    WeeklyResetTimeline(markers: markers, now: now)
                }
                .padding(24)
            }
        }
        .frame(minWidth: 820, minHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("사용량").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    Text("Orca 캐시")
                    if let checked = model.lastCheckedAt {
                        Text("·")
                        Text("\(DashboardWeeklyReset.label(checked)) KST에 캐시 읽음")
                    }
                    if model.isRefreshing {
                        ProgressView().controlSize(.small)
                        Text("계정 확인 중")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                if let scope = model.partialRefreshScope {
                    Text(scope).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            SettingsLink { Image(systemName: "gearshape").font(.title3) }
                .buttonStyle(.borderless).help("설정").accessibilityLabel("설정")
            Button { Task { await model.requestOrcaRefresh() } } label: {
                Label(model.refreshButtonTitle, systemImage: "arrow.clockwise")
            }
            .disabled(model.isRefreshing)
            .help(model.refreshButtonHelp)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func overview(selected: AccountRow?, next: (name: String, date: Date, observedAt: Date?)?, now: Date) -> some View {
        HStack(alignment: .top, spacing: columnSpacing) {
            // Which account Orca uses is already marked on each row; the summary stays provider-neutral.
            metric("표시된 계정", value: "\(model.rows.count)개",
                   detail: model.providerSections.map { "\($0.provider.title) \($0.entries.count)" }.joined(separator: " · "))
            metric("가장 가까운 주간 전체 리셋", value: next.map { DashboardWeeklyReset.label($0.date) } ?? "—",
                   detail: next.map { $0.observedAt == nil ? $0.name : "\($0.name) · 이전 관측" } ?? "확인된 일정 없음",
                   subdued: next?.observedAt != nil)
            let credits = model.rows.compactMap { row in row.usage?.resetCredits.map { (row.provider, $0.availableCount) } }
            let byProvider = UsageProvider.allCases.compactMap { provider -> String? in
                let counts = credits.filter { $0.0 == provider }.map(\.1)
                return counts.isEmpty ? nil : "\(provider.title) \(counts.reduce(0, +))"
            }
            metric("사용 가능한 리셋권", value: credits.isEmpty ? "—" : "\(credits.map(\.1).reduce(0, +))장",
                   detail: byProvider.isEmpty ? "확인된 리셋권 없음" : byProvider.joined(separator: " · "))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }

    private func metric(_ title: String, value: String, detail: String, subdued: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.system(.title, design: .rounded).weight(.semibold)).monospacedDigit()
                .foregroundStyle(subdued ? .secondary : .primary)
                .lineLimit(1).truncationMode(.middle).help(value)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func comparison(selectedID: String?, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("계정별 남은 한도").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                HStack(spacing: columnSpacing) {
                    Text("계정").frame(width: accountWidth, alignment: .leading)
                    ForEach(["5시간", "주간 전체", "주간 Fable"], id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .leading) }
                    Text("리셋권").frame(width: resetCreditWidth, alignment: .leading)
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()

                // Rows inside a provider are separated by spacing only; a rule marks each new provider.
                ForEach(Array(model.providerSections.enumerated()), id: \.element.id) { sectionIndex, section in
                    if sectionIndex > 0 {
                        Divider().padding(.top, 8)
                    }
                    Text(section.provider.title)
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 2) {
                    ForEach(section.entries) { entry in
                        let row = entry.row
                        let color = QuotaMeterTrack.accountColor(entry.index)
                        let isSelected = row.isSelected && (row.provider != .claude || selectedID == row.id)
                        let cached = model.isCached(row, at: now)
                        let fable = DashboardQuota.fable(in: row.usage)
                        HStack(spacing: columnSpacing) {
                            accountButton(row, color: color, isSelected: isSelected, cached: cached)
                                .frame(width: accountWidth, alignment: .leading)
                            quotaCell(PrimaryQuota.fiveHour.window(in: row.usage), title: "5시간", row: row, color: color, now: now, cached: cached,
                                      absentID: "session")
                            quotaCell(PrimaryQuota.weekly.window(in: row.usage), title: "주간 전체", row: row, color: color, now: now, cached: cached,
                                      absentID: "weekly")
                            quotaCell(fable, title: "주간 Fable", row: row, color: color, now: now, cached: cached,
                                      absentID: "fableWeekly")
                            resetCreditCell(row, now: now, cached: cached)
                                .frame(width: resetCreditWidth, alignment: .leading)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(isSelected ? color.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        if expandedAccount == row.id {
                            DashboardAccountDetails(model: model, row: row, referenceDate: now)
                                .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
                        }
                    }
                    }
                }
            }
            Text("시간은 리셋까지 남은 시간 · 잔여 5% 이하는 빨간색 · 이전 관측은 다시 확인이 필요한 값 · 리셋권은 Orca가 보고한 사용 가능 개수")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func accountButton(_ row: AccountRow, color: Color, isSelected: Bool, cached: Bool) -> some View {
        let isExpanded = expandedAccount == row.id
        return Button {
            expandedAccount = isExpanded ? nil : row.id
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.compactName).font(.headline).lineLimit(1)
                    let status = [row.usage?.planLabel(for: row.provider), isSelected ? "Orca 선택" : nil,
                                  row.needsSignIn ? "로그인 필요" : nil,
                                  row.usesClaudeCLI ? "CLI 조회" : nil,
                                  cached && row.usage != nil ? "이전 관측" : nil]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("account-details-toggle")
        .help(isExpanded ? "계정 상세 접기" : "계정 상세 펼치기")
        .accessibilityHint(isExpanded ? "계정 상세를 접습니다" : "사용량 관측 시각과 계정 상태를 봅니다")
    }

    private func quotaCell(_ window: QuotaWindow?, title: String, row: AccountRow, color: Color,
                           now: Date, cached: Bool, absentID: String) -> some View {
        let absent = DashboardQuota.absentText(absentID, row: row)
        return VStack(alignment: .leading, spacing: 3) {
            if let window {
                HStack(spacing: 8) {
                    QuotaMeterTrack(remainingPercent: window.remainingPercent,
                                    color: color.opacity(cached ? 0.35 : 1), height: 8)
                    Text(DashboardQuota.remainingPercent(window)).font(.callout.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(window.remainingPercent <= 5 ? .red : (cached ? .secondary : .primary))
                        .frame(width: 48, alignment: .trailing)
                }
                Text(resetCaption(window, usage: row.usage, now: now) ?? "리셋 시각 확인 불가")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(row.usage.flatMap { QuotaResetLabel.date(for: window, observedAt: $0.observedAt) }
                        .map { "\(DashboardWeeklyReset.label($0)) KST" } ?? "")
            } else {
                Text(absent).font(.callout).foregroundStyle(.secondary)
                    .help(DashboardQuota.absentHelp(absentID, row: row) ?? "")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([title, window.map(DashboardQuota.remainingPercent) ?? absent,
                             resetCaption(window, usage: row.usage, now: now), cached && window != nil ? "이전 관측" : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }

    private func resetCreditCell(_ row: AccountRow, now: Date, cached: Bool) -> some View {
        let credits = row.usage?.resetCredits
        let count = ResetCreditsLabel.count(credits)
        let expiry = ResetCreditsLabel.expiry(credits, now: now)
        return VStack(alignment: .leading, spacing: 3) {
            Text(count ?? ResetCreditsLabel.absent(row.provider))
                .font(count == nil ? .callout : .callout.weight(.semibold)).monospacedDigit()
                .foregroundStyle(count == nil || cached ? .secondary : .primary)
            if let expiry {
                Text(expiry).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .help(count == nil ? ResetCreditsLabel.help(row.provider) : (expiry.map { "다음 리셋권 \($0)" } ?? ""))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(["리셋권", count ?? ResetCreditsLabel.absent(row.provider), expiry].compactMap { $0 }.joined(separator: ", "))
    }

    private func resetCaption(_ window: QuotaWindow?, usage: UsageSnapshot?, now: Date) -> String? {
        guard let window, let usage else { return nil }
        return QuotaResetLabel.countdown(for: window, observedAt: usage.observedAt, now: now)
    }
}

private struct WeeklyResetTimeline: View {
    let markers: [ResetTimelineMarker]
    let now: Date

    @State private var width: CGFloat = 800
    private let labelWidth: CGFloat = 132
    private let laneHeight: CGFloat = 36
    private let labelHalfHeight: CGFloat = 15
    private let bendStep: CGFloat = 5
    private let inset: CGFloat = 28

    var body: some View {
        let positions = markers.map { position($0.date) }
        let placements = ResetTimelineLayout.place(positions, labelWidth: labelWidth, width: width)
        let laneCount = (placements.map(\.lane).max() ?? -1) + 1
        let maxLevel = placements.indices.filter { abs(placements[$0].labelX - positions[$0]) >= 1 }
            .map { placements[$0].bendLevel }.max() ?? -1
        // Room between the labels and the axis for the connectors' horizontal runs.
        let connectorZone = 10 + CGFloat(maxLevel + 1) * bendStep
        let axisY = 4 + CGFloat(laneCount) * laneHeight + connectorZone
        VStack(alignment: .leading, spacing: 8) {
            Text("주간 한도가 다시 차는 때 · 앞으로 7일")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if markers.isEmpty {
                Text("표시할 주간 리셋 일정이 없어요.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ZStack(alignment: .topLeading) {
                    axis(y: axisY)
                    // Connectors first, so every label and marker sits on top of the lines.
                    ForEach(Array(markers.enumerated()), id: \.element.id) { index, marker in
                        let placement = placements[index]
                        let x = position(marker.date)
                        let labelBottom = labelCenter(placement.lane, axisY: axisY, connectorZone: connectorZone) + labelHalfHeight
                        let bendY = axisY - connectorZone + 4 + CGFloat(placement.bendLevel) * bendStep
                        Path { path in
                            path.move(to: CGPoint(x: x, y: axisY))
                            if abs(placement.labelX - x) >= 1 {
                                // Right-angle elbow: up, across to the label, then up into it.
                                path.addLine(to: CGPoint(x: x, y: bendY))
                                path.addLine(to: CGPoint(x: placement.labelX, y: bendY))
                            }
                            path.addLine(to: CGPoint(x: placement.labelX, y: labelBottom))
                        }
                        .stroke(marker.color.opacity(marker.isPrevious ? 0.35 : 0.85),
                                style: StrokeStyle(lineWidth: 2, lineCap: .butt, lineJoin: .miter))
                    }
                    ForEach(Array(markers.enumerated()), id: \.element.id) { index, marker in
                        let placement = placements[index]
                        VStack(spacing: 1) {
                            Text(marker.title).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(DashboardWeeklyReset.label(marker.date)).font(.caption2).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
                        .frame(width: labelWidth)
                        .opacity(marker.isPrevious ? 0.55 : 1)
                        .position(x: placement.labelX, y: labelCenter(placement.lane, axisY: axisY, connectorZone: connectorZone))
                        .help(marker.help)
                        resetMarker(marker)
                            .position(x: position(marker.date), y: axisY)
                            .accessibilityElement()
                            .accessibilityLabel("\(marker.title), \(DashboardWeeklyReset.label(marker.date)) KST 리셋\(marker.isPrevious ? ", 이전 관측" : "")")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: axisY + 30)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
                .padding(.horizontal, 12).padding(.vertical, 12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                Text("시각은 KST · 마름모는 주간 Fable 한도 · 흐린 표시는 이전 관측")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func labelCenter(_ lane: Int, axisY: CGFloat, connectorZone: CGFloat) -> CGFloat {
        axisY - connectorZone - laneHeight / 2 - CGFloat(lane) * laneHeight
    }

    private func axis(y: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: inset, y: y))
                path.addLine(to: CGPoint(x: width - inset, y: y))
                for tick in DashboardWeeklyReset.dayTicks(after: now) {
                    let x = position(tick)
                    path.move(to: CGPoint(x: x, y: y - 4))
                    path.addLine(to: CGPoint(x: x, y: y + 4))
                }
            }
            .stroke(.tertiary, lineWidth: 1.5)
            Text("지금").font(.caption.weight(.semibold))
                .position(x: inset, y: y + 18)
            ForEach(DashboardWeeklyReset.dayTicks(after: now), id: \.self) { tick in
                Text(DashboardWeeklyReset.dayLabel(tick)).font(.caption).foregroundStyle(.secondary)
                    .position(x: position(tick), y: y + 18)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func resetMarker(_ marker: ResetTimelineMarker) -> some View {
        let color = marker.color.opacity(marker.isPrevious ? 0.45 : 1)
        if marker.kind == .fable {
            Rectangle().fill(color).frame(width: 7, height: 7).rotationEffect(.degrees(45))
        } else {
            Circle().fill(color).frame(width: 9, height: 9)
        }
    }

    private func position(_ date: Date) -> CGFloat {
        let fraction = min(max(date.timeIntervalSince(now) / DashboardWeeklyReset.horizon, 0), 1)
        return inset + fraction * max(0, width - inset * 2)
    }
}
