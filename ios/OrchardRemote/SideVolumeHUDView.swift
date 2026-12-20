import SwiftUI

/// Visual stage matching Apple's native iOS `SBVolumeHUDView` progression:
/// - `initial`: First button press medium capsule (`14 × 148pt`) for instant legibility.
/// - `slim`: Subsequent consecutive presses slim down (`7 × 148pt`) to stay unobtrusive.
/// - `expanded`: Direct touch/drag expands (`28 × 154pt`) with dynamic inverted speaker glyph and rubber-band overscroll.
enum VolumeHUDStage: Equatable {
    case initial
    case slim
    case expanded
}

/// 1:1 replica of the native iOS hardware volume HUD anchored beside the left volume buttons.
struct SideVolumeHUDView: View {
    let level: Int
    let maxLevel: Int
    let isMuted: Bool
    let stage: VolumeHUDStage
    var onDragChanged: ((Int) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil
    var onBoundaryHit: (() -> Void)? = nil

    @State private var isDragging = false
    @State private var overscroll: CGFloat = 0 // > 0 stretching upward past 100%, < 0 stretching downward past 0%
    @State private var lastBoundaryHit: Int? = nil

    private let touchWidth: CGFloat = 52
    private let touchHeight: CGFloat = 184

    private var effectiveStage: VolumeHUDStage {
        isDragging ? .expanded : stage
    }

    private var baseWidth: CGFloat {
        switch effectiveStage {
        case .initial: return 14
        case .slim: return 7
        case .expanded: return 28
        }
    }

    private var baseHeight: CGFloat {
        switch effectiveStage {
        case .initial: return 148
        case .slim: return 148
        case .expanded: return 154
        }
    }

    private var fillFraction: CGFloat {
        guard !isMuted, maxLevel > 0 else { return 0 }
        return min(1, max(0, CGFloat(level) / CGFloat(maxLevel)))
    }

    private var speakerSymbolName: String {
        if isMuted || fillFraction <= 0.001 {
            return "speaker.slash.fill"
        } else if fillFraction <= 0.33 {
            return "speaker.wave.1.fill"
        } else if fillFraction <= 0.66 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }

    private var stretchAmount: CGFloat {
        abs(overscroll)
    }

    private var renderedWidth: CGFloat {
        max(5, baseWidth - stretchAmount * 0.14)
    }

    private var renderedHeight: CGFloat {
        baseHeight + stretchAmount
    }

    private var verticalShift: CGFloat {
        // Anchor bottom edge when stretching past 100%, and top edge when stretching past 0%.
        if overscroll > 0 {
            return -stretchAmount * 0.5
        } else if overscroll < 0 {
            return stretchAmount * 0.5
        }
        return 0
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ZStack(alignment: .bottom) {
                // Pure GPU-composited dark smoked pill matching iOS SBVolumeHUDView on OLED
                // without per-frame UIVisualEffectView live blur recomputation during 120Hz animations.
                Capsule()
                    .fill(Color(white: 0.20, opacity: 0.88))

                // Track-layer speaker glyph (visible in light tint when fill is below icon)
                if effectiveStage == .expanded {
                    speakerGlyph(color: Color.white.opacity(0.72))
                        .transition(.opacity.combined(with: .scale(scale: 0.72)))
                }

                // Pure white active fill + pixel-accurate color-inverted speaker glyph clipped to fill height
                ZStack(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.white)

                    if effectiveStage == .expanded {
                        speakerGlyph(color: Color(white: 0.12))
                    }
                }
                .frame(width: renderedWidth, height: max(0, renderedHeight * fillFraction), alignment: .bottom)
                .clipped()
                .animation(
                    isDragging ? nil : .spring(response: 0.21, dampingFraction: 1.0),
                    value: fillFraction
                )
            }
            .frame(width: renderedWidth, height: renderedHeight)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        Color.white.opacity(effectiveStage == .expanded ? 0.18 : 0.10),
                        lineWidth: 0.5
                    )
            )
            .shadow(color: .black.opacity(0.62), radius: 14, x: 0, y: 4)
            .offset(y: verticalShift)
            .padding(.leading, 6)
            .animation(.spring(response: 0.26, dampingFraction: 0.78), value: effectiveStage)
            .animation(isDragging ? nil : .spring(response: 0.30, dampingFraction: 0.72), value: overscroll)
        }
        .frame(width: touchWidth, height: touchHeight, alignment: .leading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    guard let onDragChanged, maxLevel > 0 else { return }
                    if !isDragging {
                        isDragging = true
                        lastBoundaryHit = nil
                    }
                    let barHeight: CGFloat = 154
                    let barTop = (touchHeight - barHeight) * 0.5
                    let rawNormalized = 1.0 - (value.location.y - barTop) / barHeight
                    let clamped = min(1.0, max(0.0, rawNormalized))

                    // Rubber-band overscroll when pulling past 0% or 100%
                    if rawNormalized > 1.0 {
                        let extra = (rawNormalized - 1.0) * barHeight
                        overscroll = rubberBand(extra, limit: 12)
                        if lastBoundaryHit != maxLevel {
                            lastBoundaryHit = maxLevel
                            onBoundaryHit?()
                        }
                    } else if rawNormalized < 0.0 {
                        let extra = (-rawNormalized) * barHeight
                        overscroll = -rubberBand(extra, limit: 12)
                        if lastBoundaryHit != 0 {
                            lastBoundaryHit = 0
                            onBoundaryHit?()
                        }
                    } else {
                        overscroll = 0
                        if clamped > 0.04 && clamped < 0.96 {
                            lastBoundaryHit = nil
                        }
                    }

                    let target = Int((clamped * CGFloat(maxLevel)).rounded())
                    onDragChanged(target)
                }
                .onEnded { _ in
                    guard isDragging else { return }
                    isDragging = false
                    overscroll = 0
                    lastBoundaryHit = nil
                    onDragEnded?()
                }
        )
        .allowsHitTesting(onDragChanged != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("TV Volume")
        .accessibilityValue(isMuted ? "Muted" : "\(level) of \(maxLevel)")
    }

    private func speakerGlyph(color: Color) -> some View {
        Image(systemName: speakerSymbolName)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: renderedWidth, height: 22)
            .padding(.bottom, 7)
            .contentTransition(.symbolEffect(.replace))
    }

    private func rubberBand(_ distance: CGFloat, limit: CGFloat) -> CGFloat {
        guard distance > 0 else { return 0 }
        return limit * (1.0 - exp(-distance / (limit * 2.4)))
    }
}
