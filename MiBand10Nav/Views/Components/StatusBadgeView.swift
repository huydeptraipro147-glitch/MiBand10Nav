import SwiftUI

struct StatusBadgeView: View {
    let state: BandConnectionState
    let mode: TransportMode

    private var indicatorColor: Color {
        switch state {
        case .connected:
            return Color(red: 0.16, green: 0.84, blue: 0.46)
        case .scanning, .connecting, .reconnecting:
            return .orange
        case .failed:
            return .red
        case .disconnected:
            return .gray
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(indicatorColor)
                .frame(width: 7, height: 7)

            Text(state.badgeText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            if mode == .mock {
                Text("MOCK")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.yellow.opacity(0.9), in: Capsule())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.55), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(indicatorColor.opacity(0.45), lineWidth: 1)
        )
    }
}
