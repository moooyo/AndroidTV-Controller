import SwiftUI

/// Native Apple-style ultra-thin vertical volume indicator anchored near the hardware volume rockers.
struct SideVolumeHUDView: View {
    let level: Int
    let maxLevel: Int
    let isMuted: Bool

    private var fillFraction: CGFloat {
        guard !isMuted, maxLevel > 0 else { return 0 }
        return min(1, max(0, CGFloat(level) / CGFloat(maxLevel)))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(Color.white.opacity(0.16))

                Capsule()
                    .fill(Color.white)
                    .frame(height: max(0, geo.size.height * fillFraction))
                    .animation(.easeOut(duration: 0.14), value: fillFraction)
            }
        }
        .frame(width: 7, height: 132)
        .shadow(color: .black.opacity(0.65), radius: 10, x: 0, y: 2)
        .allowsHitTesting(false)
    }
}
