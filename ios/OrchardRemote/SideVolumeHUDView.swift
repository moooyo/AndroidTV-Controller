import SwiftUI

/// Native Apple-style ultra-thin vertical volume indicator anchored near the hardware volume rockers.
/// Expands smoothly when grabbed so the user can directly scrub TV volume to any level with instant interruption.
struct SideVolumeHUDView: View {
    let level: Int
    let maxLevel: Int
    let isMuted: Bool
    var onDragChanged: ((Int) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil
    #if DEBUG
    var debugForceExpanded: Bool = false
    #endif

    @State private var isDragging = false

    private var isExpanded: Bool {
        #if DEBUG
        return isDragging || debugForceExpanded
        #else
        return isDragging
        #endif
    }

    private let touchWidth: CGFloat = 44
    private let touchHeight: CGFloat = 164
    private let collapsedWidth: CGFloat = 7
    private let expandedWidth: CGFloat = 18
    private let collapsedHeight: CGFloat = 132
    private let expandedHeight: CGFloat = 148

    private var activeWidth: CGFloat { isExpanded ? expandedWidth : collapsedWidth }
    private var activeHeight: CGFloat { isExpanded ? expandedHeight : collapsedHeight }

    private var fillFraction: CGFloat {
        guard !isMuted, maxLevel > 0 else { return 0 }
        return min(1, max(0, CGFloat(level) / CGFloat(maxLevel)))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(Color.white.opacity(isExpanded ? 0.22 : 0.16))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                Color.white.opacity(isExpanded ? 0.24 : 0.0),
                                lineWidth: 0.5
                            )
                    )

                Capsule()
                    .fill(Color.white)
                    .frame(height: max(0, activeHeight * fillFraction))
                    .animation(isDragging ? nil : .easeOut(duration: 0.09), value: fillFraction)
            }
            .frame(width: activeWidth, height: activeHeight)
            .clipShape(Capsule())
            .shadow(color: .black.opacity(0.65), radius: 10, x: 0, y: 2)
            .padding(.leading, 6)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isExpanded)
        }
        .frame(width: touchWidth, height: touchHeight, alignment: .leading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    guard let onDragChanged, maxLevel > 0 else { return }
                    if !isDragging {
                        isDragging = true
                    }
                    let barHeight = expandedHeight
                    let barTop = (touchHeight - barHeight) * 0.5
                    let normalized = 1.0 - min(1.0, max(0.0, (value.location.y - barTop) / barHeight))
                    let target = Int((normalized * CGFloat(maxLevel)).rounded())
                    onDragChanged(target)
                }
                .onEnded { _ in
                    guard isDragging else { return }
                    isDragging = false
                    onDragEnded?()
                }
        )
        .allowsHitTesting(onDragChanged != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("TV Volume")
        .accessibilityValue(isMuted ? "Muted" : "\(level) of \(maxLevel)")
    }
}
