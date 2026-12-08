import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: MonitorModel
    @State private var orcaPath = ""

    var body: some View {
        Form {
            TextField("Orca 실행 파일", text: $orcaPath, prompt: Text("자동 감지"))
            Text("Claude 로그인은 공식 Claude CLI에서 완료하세요. 계정과 사용량은 이 Mac의 Orca에서 읽습니다.")
                .font(.caption).foregroundStyle(.secondary)
            Button("저장") {
                Task { await model.saveOrcaExecutable(orcaPath) }
            }
            .disabled(model.isRefreshing)
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { orcaPath = model.orcaExecutable }
    }
}
