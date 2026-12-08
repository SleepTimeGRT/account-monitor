import MonitorCore
import SwiftUI

struct DashboardAccountDetails: View {
    let row: AccountRow
    let referenceDate: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.status)
            if let usage = row.usage {
                if usage.observedAt.timeIntervalSince1970 > 0 {
                    Text("마지막 관측 · \(DashboardWeeklyReset.label(usage.observedAt)) KST")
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
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }
}
