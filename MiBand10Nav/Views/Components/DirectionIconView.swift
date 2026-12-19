import SwiftUI

struct DirectionIconView: View {
    let direction: TurnDirection
    var size: CGFloat = 28
    var foregroundColor: Color = .white

    var body: some View {
        Image(systemName: direction.symbolName)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(foregroundColor)
            .frame(width: size + 8, height: size + 8)
            .accessibilityLabel(direction.shortLabel)
    }
}
