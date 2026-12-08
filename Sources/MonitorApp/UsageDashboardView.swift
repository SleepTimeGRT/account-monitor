import MonitorCore
import SwiftUI

struct DashboardView: View {
    @ObservedObject var model: MonitorModel
    let referenceDate: Date

    @State private var expandedAccount: String?

    private let accountWidth: CGFloat = 192
    private let columnSpacing: CGFloat = 24

    var body: some View {
        // An account refresh can finish between timeline ticks.
        let now = max(referenceDate, Date.now)
        let selected = model.selectedAccount
        let resets = model.rows.enumerated().compactMap { index, row -> WeeklyResetRow? in
            guard !row.needsSignIn, let usage = row.usage else { return nil }
            let events = DashboardWeeklyReset.events(in: usage, now: now).sorted { $0.date < $1.date }
            guard let earliest = events.first else { return nil }
            let previousObservation = model.notice != nil || usage.isStale(at: now)
            return WeeklyResetRow(id: row.id, name: row.compactName, events: events, earliest: earliest.date,
                                  color: QuotaMeterTrack.accountColor(index), observedAt: previousObservation ? usage.observedAt : nil)
        }.sorted { $0.earliest < $1.earliest }
        let nextOverall = resets.compactMap { row in
            row.events.first { $0.kind == .overall }.map { event in
                (name: row.name, date: event.date, observedAt: row.observedAt)
            }
        }.min { $0.date < $1.date }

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
                    WeeklyResetTimeline(rows: resets, now: now)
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
            }
            Spacer()
            SettingsLink { Image(systemName: "gearshape").font(.title3) }
                .buttonStyle(.borderless).help("설정").accessibilityLabel("설정")
            Button { Task { await model.requestOrcaRefresh() } } label: {
                Label(model.hasHiddenAccounts ? "캐시 다시 읽기" : "Orca에서 새로 조회", systemImage: "arrow.clockwise")
            }
            .disabled(model.isRefreshing)
            .help(model.hasHiddenAccounts
                  ? "숨긴 계정을 새로 조회하지 않도록 Orca에 저장된 캐시만 읽습니다."
                  : "Orca에 Claude 사용량 갱신을 요청합니다.")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func overview(selected: AccountRow?, next: (name: String, date: Date, observedAt: Date?)?, now: Date) -> some View {
        HStack(alignment: .top, spacing: columnSpacing) {
            if let selected {
                metric("Orca 선택 계정", value: selected.compactName, detail: "Orca 선택")
                quotaMetric("5시간 남음", kind: .fiveHour, row: selected, now: now)
                quotaMetric("주간 전체 남음", kind: .weekly, row: selected, now: now)
            } else {
                metric("표시된 계정", value: "\(model.rows.count)", detail: "")
            }
            metric("가장 가까운 주간 전체 리셋", value: next.map { DashboardWeeklyReset.label($0.date) } ?? "—",
                   detail: next.map { $0.observedAt == nil ? $0.name : "\($0.name) · 이전 관측" } ?? "확인된 일정 없음",
                   subdued: next?.observedAt != nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }

    private func quotaMetric(_ title: String, kind: PrimaryQuota, row: AccountRow, now: Date) -> some View {
        let window = kind.window(in: row.usage)
        let cached = model.notice != nil || row.quotaNeedsRefresh(at: now)
        let detail: String
        if cached {
            detail = "이전 관측"
        } else {
            detail = resetCaption(window, usage: row.usage, now: now) ?? "확인 불가"
        }
        return metric(title, value: window.map(DashboardQuota.remainingPercent) ?? "—", detail: detail, subdued: cached)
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
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()

                ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                    let color = QuotaMeterTrack.accountColor(index)
                    let isSelected = selectedID == row.id
                    let cached = model.notice != nil || row.quotaNeedsRefresh(at: now)
                    let fable = DashboardQuota.fable(in: row.usage)
                    HStack(spacing: columnSpacing) {
                        accountButton(row, color: color, isSelected: isSelected, cached: cached)
                            .frame(width: accountWidth, alignment: .leading)
                        quotaCell(PrimaryQuota.fiveHour.window(in: row.usage), title: "5시간", row: row, color: color, now: now, cached: cached)
                        quotaCell(PrimaryQuota.weekly.window(in: row.usage), title: "주간 전체", row: row, color: color, now: now, cached: cached)
                        quotaCell(fable, title: "주간 Fable", row: row, color: color, now: now, cached: cached)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(isSelected ? color.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    if expandedAccount == row.id {
                        DashboardAccountDetails(model: model, row: row, referenceDate: now)
                            .padding(.horizontal, 12).padding(.bottom, 10)
                    }
                    Divider()
                }
            }
            Text("시간은 리셋까지 남은 시간 · 잔여 5% 이하는 빨간색 · 이전 관측은 다시 확인이 필요한 값")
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
                    let status = [isSelected ? "Orca 선택" : nil,
                                  row.needsSignIn ? "로그인 필요" : nil,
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
        .help(isExpanded ? "계정 상세 접기" : "계정 상세 펼치기")
        .accessibilityHint(isExpanded ? "계정 상세를 접습니다" : "사용량 관측 시각과 계정 상태를 봅니다")
    }

    private func quotaCell(_ window: QuotaWindow?, title: String, row: AccountRow, color: Color,
                           now: Date, cached: Bool, absent: String = "확인 불가") -> some View {
        VStack(alignment: .leading, spacing: 3) {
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
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([title, window.map(DashboardQuota.remainingPercent) ?? absent,
                             resetCaption(window, usage: row.usage, now: now), cached && window != nil ? "이전 관측" : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }

    private func resetCaption(_ window: QuotaWindow?, usage: UsageSnapshot?, now: Date) -> String? {
        guard let window, let usage else { return nil }
        return QuotaResetLabel.countdown(for: window, observedAt: usage.observedAt, now: now)
    }
}

private struct WeeklyResetRow: Identifiable {
    let id: String
    let name: String
    let events: [DashboardWeeklyReset.Event]
    let earliest: Date
    let color: Color
    let observedAt: Date?

    var markerColor: Color { color.opacity(observedAt == nil ? 1 : 0.5) }
}

private struct WeeklyResetTimeline: View {
    let rows: [WeeklyResetRow]
    let now: Date
    private let labelWidth: CGFloat = 220

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("주간 한도 리셋 · 앞으로 7일")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if rows.isEmpty {
                Text("표시할 주간 리셋 일정이 없어요.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    HStack(spacing: 18) {
                        Text("리셋 시각 (KST)").frame(width: labelWidth, alignment: .leading)
                        GeometryReader { proxy in
                            ForEach(0...7, id: \.self) { day in
                                Text(day == 0 ? "지금" : DashboardWeeklyReset.label(now + Double(day) * 86_400, includeTime: false))
                                    .position(x: axisPosition(Double(day) / 7, width: proxy.size.width), y: 9)
                            }
                        }.frame(height: 18).accessibilityHidden(true)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(rows) { row in
                        HStack(spacing: 18) {
                            HStack(spacing: 8) {
                                Circle().fill(row.markerColor).frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.name).fontWeight(.medium).lineLimit(1)
                                    if let observedAt = row.observedAt {
                                        Text("이전 관측").foregroundStyle(.secondary)
                                            .help("마지막 관측 · \(DashboardWeeklyReset.label(observedAt)) KST")
                                    }
                                }
                                Spacer(minLength: 4)
                                VStack(alignment: .trailing, spacing: 2) {
                                    ForEach(row.events, id: \.kind) { event in
                                        let date = DashboardWeeklyReset.label(event.date)
                                        Text(event.kind == .fable ? "Fable \(date)" : row.events.count > 1 ? "전체 \(date)" : date)
                                    }
                                }
                                .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                            }
                            .frame(width: labelWidth)
                            GeometryReader { proxy in
                                let start = axisPosition(0, width: proxy.size.width)
                                let end = axisPosition(1, width: proxy.size.width)
                                Path { path in
                                    path.move(to: CGPoint(x: start, y: 9))
                                    path.addLine(to: CGPoint(x: end, y: 9))
                                    for day in 0...7 {
                                        let x = axisPosition(Double(day) / 7, width: proxy.size.width)
                                        path.move(to: CGPoint(x: x, y: 6))
                                        path.addLine(to: CGPoint(x: x, y: 12))
                                    }
                                }
                                .stroke(.quaternary, lineWidth: 1)
                                let separation = row.events.last.map { $0.date.timeIntervalSince(row.earliest) } ?? 0
                                let markersOverlap = row.events.count > 1 && separation / DashboardWeeklyReset.horizon * (end - start) < 12
                                ForEach(row.events, id: \.kind) { event in
                                    let offset: CGFloat = event.kind == .fable ? 5 : -5
                                    resetMarker(event.kind, color: row.markerColor)
                                        .position(x: axisPosition(event.date.timeIntervalSince(now) / DashboardWeeklyReset.horizon, width: proxy.size.width),
                                                  y: markersOverlap ? 9 + offset : 9)
                                }
                            }
                            .frame(height: 18).accessibilityHidden(true)
                        }
                        .font(.caption)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("weekly-reset-row")
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    @ViewBuilder
    private func resetMarker(_ kind: DashboardWeeklyReset.Kind, color: Color) -> some View {
        if kind == .fable {
            Rectangle().fill(color).frame(width: 6, height: 6).rotationEffect(.degrees(45))
        } else {
            Circle().fill(color).frame(width: 9, height: 9)
        }
    }

    private func axisPosition(_ fraction: Double, width: CGFloat) -> CGFloat {
        22 + fraction * max(0, width - 44)
    }
}
