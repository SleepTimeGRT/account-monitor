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

                if !model.hiddenAccounts.isEmpty {
                    Section("숨긴 계정") {
                        ForEach(model.hiddenAccounts) { row in
                            HStack(spacing: 12) {
                                Text(row.name).lineLimit(2).textSelection(.enabled)
                                Spacer()
                                Button("다시 표시") {
                                    model.setAccountHidden(row, hidden: false)
                                }
                            }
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
