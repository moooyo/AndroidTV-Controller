import SwiftUI

/// 1:1 recreation of Apple TV iOS Remote's native text input state:
/// keeps the top bar intact, compresses the touchpad above, and docks a dark capsule
/// text field (with inline 32x32 clear/backspace button) + circular close button flush above the iOS keyboard.
struct InlineKeyboardStageView: View {
    @Binding var text: String
    let onNavigate: (RemoteNavDirection) -> Void
    let onSelectTap: () -> Void
    let onTextEdited: (String, Bool) -> Void
    let onSubmit: (String) -> Void
    let onBackspace: () -> Void
    let onDismiss: () -> Void

    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(spacing: 10) {
            // Compressed upper touchpad for cursor / suggestion navigation while typing
            TouchpadView(
                showPlaybackControls: false,
                isLive: false,
                canSkipPrevious: false,
                canSkipNext: false,
                onNavigate: onNavigate,
                onSelectTap: onSelectTap,
                onSelectLongPressStart: {},
                onSelectLongPressEnd: {},
                onSkipBack10: {},
                onSkipForward10: {},
                onSkipPrevious: {},
                onSkipNext: {},
                onShowInfo: {},
                onToggleCaptions: {}
            )
            .opacity(0.75)

            // Capsule input pill + circular dismiss X anchored flush above system keyboard
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    TextField(text: $text, prompt: Text("Type on TV").foregroundStyle(.white.opacity(0.35))) {
                        EmptyView()
                    }
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.white)
                        .tint(.blue)
                        .focused($isFieldFocused)
                        .submitLabel(.send)
                        .autocorrectionDisabled(false)
                        .onSubmit {
                            let payload = text
                            HapticsEngine.shared.buttonClick()
                            isFieldFocused = false
                            onSubmit(payload)
                        }
                        .onChange(of: text) { _, newValue in
                            onTextEdited(newValue, false)
                        }

                    if !text.isEmpty {
                        Button {
                            HapticsEngine.shared.navigationTick(intensity: 0.4)
                            text = ""
                            onTextEdited("", true)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(.white.opacity(0.42))
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityLabel("Clear text")
                    } else {
                        Button {
                            HapticsEngine.shared.navigationTick(intensity: 0.4)
                            onBackspace()
                        } label: {
                            Image(systemName: "delete.left")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.white.opacity(0.5))
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityLabel("Delete on TV")
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .frame(height: 46)
                .background(
                    Capsule()
                        .fill(Color(red: 0.11, green: 0.11, blue: 0.118))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                )
                .contentShape(Capsule())
                .onTapGesture {
                    isFieldFocused = true
                }

                Button {
                    HapticsEngine.shared.navigationTick()
                    isFieldFocused = false
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 46, height: 46)
                        .background(
                            Circle()
                                .fill(Color(red: 0.173, green: 0.173, blue: 0.18))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
                        )
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Close keyboard")
            }
        }
        .task {
            // Double-check focus after transition settles so iOS always presents the software keyboard reliably
            try? await Task.sleep(nanoseconds: 60_000_000)
            isFieldFocused = true
            try? await Task.sleep(nanoseconds: 220_000_000)
            if !isFieldFocused {
                isFieldFocused = true
            }
        }
    }
}
