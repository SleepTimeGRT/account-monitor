import SwiftUI

struct QuotaMeterTrack: View {
    let remainingPercent: Double
    let color: Color
    let height: CGFloat

    private static let palette: [Color] = [.blue, .orange, .pink, .teal, .purple, .green, .indigo]

    static func accountColor(_ index: Int) -> Color {
        palette[index % palette.count]
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color)
                    .frame(width: proxy.size.width * remainingPercent / 100)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
