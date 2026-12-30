import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Pure OLED black Lock Screen, StandBy, and Dynamic Island Live Activity
/// strictly following Apple's TrueDepth camera cutout geometry:
/// - `.leading` / `.trailing` stay compact beside the hardware cutout (~95pt each).
/// - `.center` spans full width directly below the cutout for unobstructed titles & LIVE status.
/// - `.bottom` spans full width for the sleek VOD progress bar + 5 interactive control groups.
struct OrchardLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OrchardRemoteAttributes.self) { context in
            LockScreenRemoteView(
                deviceName: context.attributes.deviceName,
                state: context.state
            )
            .activityBackgroundTint(Color.black.opacity(0.45))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // Left of TrueDepth camera cutout: generous inset from the 44pt top-left corner curve
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Text(verbatim: "TV")
                            .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.white))

                        Text(context.state.appName ?? context.attributes.deviceName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                    .padding(.leading, 10)
                    .padding(.top, 4)
                }

                // Right of TrueDepth camera cutout: matching inset from the 44pt top-right corner curve
                DynamicIslandExpandedRegion(.trailing) {
                    LiveActivityVolumeBadge(
                        level: context.state.volumeLevel,
                        isMuted: context.state.isMuted
                    )
                    .padding(.trailing, 10)
                    .padding(.top, 4)
                }

                // Full width below the camera cutout: optional cover art + unobstructed video title + LIVE badge
                DynamicIslandExpandedRegion(.center) {
                    let artworkImage = SharedLiveActivityArtworkStore.loadUIImage(fileName: context.state.artworkFileName)
                    HStack(alignment: .center, spacing: 10) {
                        if let artworkImage {
                            LiveActivityArtworkThumbnail(image: artworkImage, size: 38, cornerRadius: 8.5)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(context.state.displayTitle)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                if context.state.isLive {
                                    LiveActivityLiveBadge(compact: true)
                                }
                            }

                            if artworkImage != nil {
                                Text(expandedSubtitle(deviceName: context.attributes.deviceName, state: context.state))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.56))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 3)
                }

                // Full width bottom region: concentric horizontal & bottom padding so capsules align cleanly inside 44pt curves
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        if context.state.hasDeterminateProgress {
                            LiveActivityProgressBar(state: context.state, compact: true)
                        }
                        LiveActivityControlRow(state: context.state, compact: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                if let artworkImage = SharedLiveActivityArtworkStore.loadUIImage(fileName: context.state.artworkFileName) {
                    LiveActivityArtworkThumbnail(
                        image: artworkImage,
                        size: 22,
                        cornerRadius: 6,
                        borderOpacity: 0.16
                    )
                    .padding(.leading, 1)
                } else {
                    Image(systemName: "tv.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.leading, 2)
                }
            } compactTrailing: {
                // Non-interactive status indicator matching Apple Now Playing semantics
                if context.state.isLive {
                    Circle()
                        .fill(Color(red: 1.0, green: 0.27, blue: 0.23))
                        .frame(width: 7, height: 7)
                        .padding(.trailing, 4)
                } else if context.state.isPlaying {
                    Image(systemName: "waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.trailing, 3)
                } else {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(.trailing, 3)
                }
            } minimal: {
                if let artworkImage = SharedLiveActivityArtworkStore.loadUIImage(fileName: context.state.artworkFileName) {
                    LiveActivityArtworkThumbnail(
                        image: artworkImage,
                        size: 20,
                        isCircular: true,
                        borderOpacity: 0.16
                    )
                } else {
                    Image(systemName: "tv.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .keylineTint(Color.white.opacity(0.22))
        }
    }

    private func expandedSubtitle(
        deviceName: String,
        state: OrchardRemoteAttributes.ContentState
    ) -> String {
        if let appName = state.appName, !appName.isEmpty, appName != state.displayTitle {
            return "\(deviceName) · \(appName)"
        }
        return deviceName
    }
}
