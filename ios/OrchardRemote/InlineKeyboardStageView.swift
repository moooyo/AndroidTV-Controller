import ATVRemoteKit
import SwiftUI
import UIKit

/// 1:1 recreation of Apple TV iOS Remote's native text input state:
/// keeps the top bar intact, compresses the touchpad above, optionally mirrors TV search completions,
/// and docks an adaptive dark capsule text field + circular close button flush above the iOS keyboard.
struct InlineKeyboardStageView: View {
    @Binding var text: String
    let fieldTraits: RemoteImeFieldTraits
    let completions: [RemoteImeCompletion]
    let onNavigate: (RemoteNavDirection) -> Void
    let onSelectTap: () -> Void
    let onTextEdited: (String, Bool) -> Void
    let onComposingChanged: (Bool) -> Void
    let onSelectCompletion: (RemoteImeCompletion) -> Void
    let onSubmit: (String) -> Void
    let onBackspace: () -> Void
    let onDismiss: () -> Void

    @State private var isFieldFocused: Bool = false
    @State private var isComposing: Bool = false
    @State private var hasVisibleText: Bool = false
    @State private var clearGeneration: Int = 0

    private var needsInlineSubmitButton: Bool {
        switch fieldTraits.keyboardKind {
        case .numberPad, .decimalPad, .phonePad:
            return true
        case .default, .url, .emailAddress, .numbersAndPunctuation:
            return false
        }
    }

    private var resolvedPlaceholder: String {
        fieldTraits.hintText.isEmpty ? String(localized: "Type on TV") : fieldTraits.hintText
    }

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

            if !completions.isEmpty {
                completionsBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Capsule input pill + circular dismiss X anchored flush above system keyboard
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    if fieldTraits.isSecure {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                    }

                    ComposingAwareTextField(
                        text: $text,
                        isFocused: $isFieldFocused,
                        clearGeneration: clearGeneration,
                        fieldTraits: fieldTraits,
                        placeholder: resolvedPlaceholder,
                        onCommittedEdit: onTextEdited,
                        onComposingChanged: { composing in
                            isComposing = composing
                            onComposingChanged(composing)
                        },
                        onVisibleTextChanged: { visible in
                            if hasVisibleText != visible {
                                hasVisibleText = visible
                            }
                        },
                        onSubmit: { payload in
                            HapticsEngine.shared.buttonClick()
                            isFieldFocused = false
                            onSubmit(payload)
                        }
                    )
                    .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 46)

                    if hasVisibleText || !text.isEmpty {
                        Button {
                            HapticsEngine.shared.navigationTick(intensity: 0.4)
                            clearGeneration &+= 1
                            isComposing = false
                            hasVisibleText = false
                            text = ""
                            onComposingChanged(false)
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

                        if needsInlineSubmitButton {
                            Button {
                                HapticsEngine.shared.buttonClick()
                                isFieldFocused = false
                                isComposing = false
                                onComposingChanged(false)
                                onSubmit(text)
                            } label: {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.system(size: 24))
                                    .foregroundStyle(.white)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(ScalePressButtonStyle())
                            .accessibilityLabel("Submit")
                        }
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
                    isComposing = false
                    onComposingChanged(false)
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
        .animation(.spring(response: 0.24, dampingFraction: 0.88), value: completions.isEmpty)
        .onAppear {
            hasVisibleText = !text.isEmpty
        }
        .onChange(of: text) { _, newValue in
            if !isComposing {
                hasVisibleText = !newValue.isEmpty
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

    private var completionsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(completions.enumerated()), id: \.offset) { _, completion in
                    Button {
                        HapticsEngine.shared.buttonClick()
                        isFieldFocused = false
                        isComposing = false
                        onComposingChanged(false)
                        onSelectCompletion(completion)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.48))
                            Text(completion.displayText)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(
                            Capsule()
                                .fill(Color(red: 0.145, green: 0.145, blue: 0.16))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 36)
    }
}

/// UIKit `UITextField` bridge that inspects `markedTextRange` so uncommitted CJK IME pre-edit text
/// (e.g. Chinese Pinyin before candidate selection) is never pushed to the TV prematurely.
private final class AutoFocusingTextField: UITextField {
    var wantsFocus: Bool = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && wantsFocus && !isFirstResponder {
            Task { @MainActor [weak self] in
                guard let self, self.window != nil, self.wantsFocus, !self.isFirstResponder else { return }
                self.becomeFirstResponder()
            }
        }
    }
}

private struct ComposingAwareTextField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let clearGeneration: Int
    let fieldTraits: RemoteImeFieldTraits
    let placeholder: String
    let onCommittedEdit: (String, Bool) -> Void
    let onComposingChanged: (Bool) -> Void
    let onVisibleTextChanged: (Bool) -> Void
    let onSubmit: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> AutoFocusingTextField {
        let field = AutoFocusingTextField()
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.font = .systemFont(ofSize: 16, weight: .regular)
        field.textColor = .white
        field.tintColor = .systemBlue
        field.keyboardAppearance = .dark
        field.enablesReturnKeyAutomatically = false
        applyTraits(fieldTraits, placeholder: placeholder, to: field, reloadIfActive: false)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.text = text
        field.wantsFocus = isFocused
        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        context.coordinator.lastCommittedText = text
        context.coordinator.lastClearGeneration = clearGeneration
        context.coordinator.lastAppliedTraits = fieldTraits
        context.coordinator.lastAppliedPlaceholder = placeholder
        return field
    }

    func updateUIView(_ uiView: AutoFocusingTextField, context: Context) {
        context.coordinator.parent = self
        uiView.wantsFocus = isFocused

        if context.coordinator.lastAppliedTraits != fieldTraits
            || context.coordinator.lastAppliedPlaceholder != placeholder {
            let traitsChanged = context.coordinator.lastAppliedTraits != fieldTraits
            context.coordinator.lastAppliedTraits = fieldTraits
            context.coordinator.lastAppliedPlaceholder = placeholder
            applyTraits(
                fieldTraits,
                placeholder: placeholder,
                to: uiView,
                reloadIfActive: traitsChanged && uiView.markedTextRange == nil
            )
        }

        if context.coordinator.lastClearGeneration != clearGeneration {
            context.coordinator.lastClearGeneration = clearGeneration
            context.coordinator.wasComposing = false
            context.coordinator.lastCommittedText = ""
            if uiView.markedTextRange != nil {
                uiView.unmarkText()
            }
            if uiView.text != "" {
                uiView.text = ""
            }
        } else if uiView.markedTextRange == nil && uiView.text != text {
            uiView.text = text
            context.coordinator.lastCommittedText = text
        }

        if isFocused && !uiView.isFirstResponder && uiView.window != nil {
            Task { @MainActor [weak uiView] in
                guard let uiView, uiView.window != nil, uiView.wantsFocus, !uiView.isFirstResponder else { return }
                uiView.becomeFirstResponder()
            }
        } else if !isFocused && uiView.isFirstResponder {
            Task { @MainActor [weak uiView] in
                guard let uiView, !uiView.wantsFocus, uiView.isFirstResponder else { return }
                uiView.resignFirstResponder()
            }
        }
    }

    private func applyTraits(
        _ traits: RemoteImeFieldTraits,
        placeholder: String,
        to field: UITextField,
        reloadIfActive: Bool
    ) {
        let keyboardType: UIKeyboardType = switch traits.keyboardKind {
        case .default: .default
        case .url: .URL
        case .emailAddress: .emailAddress
        case .numberPad: .numberPad
        case .decimalPad: .decimalPad
        case .numbersAndPunctuation: .numbersAndPunctuation
        case .phonePad: .phonePad
        }

        let returnKeyType: UIReturnKeyType = switch traits.returnKeyKind {
        case .send: .send
        case .go: .go
        case .search: .search
        case .next: .next
        case .done: .done
        }

        let autocapitalizationType: UITextAutocapitalizationType = switch traits.autocapitalization {
        case .none: .none
        case .words: .words
        case .sentences: .sentences
        case .allCharacters: .allCharacters
        }

        let autocorrectionType: UITextAutocorrectionType = traits.disableAutocorrection ? .no : .default

        var inputTraitsChanged = false
        if field.keyboardType != keyboardType {
            field.keyboardType = keyboardType
            inputTraitsChanged = true
        }
        if field.returnKeyType != returnKeyType {
            field.returnKeyType = returnKeyType
            inputTraitsChanged = true
        }
        if field.autocapitalizationType != autocapitalizationType {
            field.autocapitalizationType = autocapitalizationType
            inputTraitsChanged = true
        }
        if field.autocorrectionType != autocorrectionType {
            field.autocorrectionType = autocorrectionType
            inputTraitsChanged = true
        }
        if field.isSecureTextEntry != traits.isSecure {
            field.isSecureTextEntry = traits.isSecure
            inputTraitsChanged = true
        }

        field.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.35)]
        )

        if reloadIfActive && inputTraitsChanged && field.isFirstResponder {
            field.reloadInputViews()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ComposingAwareTextField
        var wasComposing: Bool = false
        var lastCommittedText: String = ""
        var lastClearGeneration: Int = 0
        var lastAppliedTraits: RemoteImeFieldTraits?
        var lastAppliedPlaceholder: String = ""

        init(parent: ComposingAwareTextField) {
            self.parent = parent
        }

        @objc func editingChanged(_ textField: UITextField) {
            handleTextFieldMutation(textField)
        }

        func textFieldDidChangeSelection(_ textField: UITextField) {
            // Some CJK keyboards commit text via unmarkText() without re-firing editingChanged.
            if textField.markedTextRange == nil && wasComposing {
                handleTextFieldMutation(textField)
            }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if textField.markedTextRange != nil {
                textField.unmarkText()
            }
            let payload = textField.text ?? ""
            wasComposing = false
            lastCommittedText = payload
            parent.onComposingChanged(false)
            parent.onVisibleTextChanged(!payload.isEmpty)
            if parent.text != payload {
                parent.text = payload
            }
            textField.resignFirstResponder()
            parent.onSubmit(payload)
            return false
        }

        private func handleTextFieldMutation(_ textField: UITextField) {
            let currentText = textField.text ?? ""
            let isComposing = textField.markedTextRange != nil

            parent.onVisibleTextChanged(!currentText.isEmpty)
            if isComposing != wasComposing {
                parent.onComposingChanged(isComposing)
            }

            if isComposing {
                wasComposing = true
                return
            }

            let didFinishComposing = wasComposing
            wasComposing = false

            guard currentText != lastCommittedText else { return }
            lastCommittedText = currentText
            if parent.text != currentText {
                parent.text = currentText
            }
            parent.onCommittedEdit(currentText, didFinishComposing)
        }
    }
}
