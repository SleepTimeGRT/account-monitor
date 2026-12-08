import MonitorCore
import SwiftUI

struct ChromeProfileButton: View {
    let accountID: String
    let email: String
    var provider: UsageProvider = .claude

    @State private var isOpening = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                isOpening = true
                errorMessage = nil
                Task {
                    defer { isOpening = false }
                    do {
                        try await ChromeAccountBrowser.open(accountID: accountID, email: email, provider: provider)
                    } catch {
                        errorMessage = (error as? LocalizedError)?.errorDescription
                            ?? "계정별 Chrome 창을 열지 못했습니다."
                    }
                }
            } label: {
                Label(isOpening ? "Chrome 여는 중…" : "Chrome에서 열기", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.borderless)
            .disabled(isOpening)
            .accessibilityHint("이 계정의 전용 Chrome 프로필에서 \(provider.title) 웹을 엽니다.")

            if let errorMessage {
                Text(errorMessage).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
    }
}
