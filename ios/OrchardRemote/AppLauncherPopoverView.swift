import CompanionClient
import SwiftUI
import UIKit

/// Design 2 (finalized): Generous, 120Hz GPU-composited dark glass popover anchored
/// directly above the bottom-right [TV] button. Uses full 68x68pt crisp Retina TV app icons
/// without expensive live backdrop blur re-rasterization during spring scaling.
struct AppLauncherPopoverView: View {
    let apps: [TVAppItem]
    let isCompanionPaired: Bool
    let canCastLink: Bool
    let isLoadingApps: Bool
    let iconProvider: (TVAppItem) -> UIImage?
    let onSelectApp: (TVAppItem) -> Void
    let onCastClipboardLink: () -> Void
    let onOpenPairing: () -> Void
    let onDismiss: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 16), count: 3)

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                popoverBody
            }
            .padding(.trailing, 18)
            .padding(.bottom, 134)
        }
    }

    @ViewBuilder
    private var popoverBody: some View {
        VStack(spacing: 0) {
            if !isCompanionPaired {
                VStack(spacing: 12) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.white.opacity(0.84))
                    Text("Pair Companion to sync TV apps")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .multilineTextAlignment(.center)
                    Button("Pair Now") {
                        HapticsEngine.shared.buttonClick()
                        onOpenPairing()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.white))
                }
                .padding(.vertical, 22)
                .padding(.horizontal, 20)
            } else if apps.isEmpty && isLoadingApps {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("Syncing TV apps…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                }
                .padding(.vertical, 28)
                .padding(.horizontal, 20)
            } else if apps.isEmpty {
                Text("No TV apps found")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.vertical, 28)
                    .padding(.horizontal, 20)
            } else {
                let needsScroll = apps.count > 6
                if needsScroll {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVGrid(columns: columns, spacing: 18) {
                            ForEach(apps) { app in
                                appTile(app)
                            }
                        }
                        .padding(18)
                    }
                    .frame(maxHeight: 288)
                } else {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(apps) { app in
                            appTile(app)
                        }
                    }
                    .padding(18)
                }
            }

            if canCastLink {
                Rectangle()
                    .fill(Color.white.opacity(0.1))
                    .frame(height: 0.5)
                    .padding(.horizontal, 16)

                Button {
                    HapticsEngine.shared.buttonClick()
                    onCastClipboardLink()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "airplayvideo")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        Text("Cast Clipboard Link")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ScalePressButtonStyle())
            }
        }
        .frame(width: 306)
        .background(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.165, green: 0.165, blue: 0.18).opacity(0.97),
                            Color(red: 0.115, green: 0.115, blue: 0.128).opacity(0.97)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .shadow(color: .black.opacity(0.62), radius: 18, x: 0, y: 10)
                .overlay(
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.22), Color.white.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.6
                        )
                )
        )
    }

    @ViewBuilder
    private func appTile(_ app: TVAppItem) -> some View {
        Button {
            HapticsEngine.shared.buttonClick()
            onSelectApp(app)
        } label: {
            VStack(spacing: 7) {
                ZStack {
                    if let uiImage = iconProvider(app) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .interpolation(.high)
                            .antialiased(true)
                            .scaledToFill()
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(red: 0.2, green: 0.2, blue: 0.22))
                            .overlay(
                                Text(String(app.label.prefix(1)).uppercased())
                                    .font(.system(size: 24, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.65))
                            )
                    }
                }
                .frame(width: 68, height: 68)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(red: 0.15, green: 0.15, blue: 0.17))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                )

                Text(app.label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
            }
        }
        .buttonStyle(ScalePressButtonStyle())
    }
}

struct ScalePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.91 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
