import MonitorCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: MonitorModel
    @State private var orcaPath = ""

    var body: some View {
        ScrollView {
            Form {
                TextField("Orca 실행 파일", text: $orcaPath, prompt: Text("자동 감지"))
                Text("Claude 로그인은 공식 Claude CLI에서 완료하세요. 계정과 사용량은 이 Mac의 Orca에서 읽습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("저장") {
                    Task { await model.saveOrcaExecutable(orcaPath) }
                }
                .disabled(model.isRefreshing)

                if model.hasHiddenAccounts {
                    Section("숨긴 계정") {
                        Text("숨긴 계정이 있는 서비스(\(UsageProvider.allCases.filter { model.pausedProviders.contains($0) }.map(\.title).joined(separator: ", ")))는 Orca 캐시만 읽습니다. 그 서비스의 계정을 모두 다시 표시하면 사용량 갱신 요청을 재개합니다.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(model.hiddenAccounts) { row in
                            HStack(spacing: 12) {
                                Text("\(row.provider.title) · \(row.name)").lineLimit(2).textSelection(.enabled)
                                Spacer()
                                Button("다시 표시") {
                                    model.setAccountHidden(row, hidden: false)
                                }
                            }
                        }
                        if model.hiddenAccountCount > model.hiddenAccounts.count {
                            Text("현재 Orca 목록에 없는 계정의 숨김 설정도 저장되어 있습니다.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button("숨긴 계정 모두 다시 표시") {
                            model.restoreAllHiddenAccounts()
                        }
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 500)
        .frame(minHeight: 200, idealHeight: 300, maxHeight: 520)
        .onAppear { orcaPath = model.orcaExecutable }
    }
}
