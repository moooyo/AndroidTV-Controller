import Foundation

/// Cross-platform representation of Android `EditorInfo` (`inputType`, `imeOptions`, `hintText`)
/// mapped to iOS text input traits without coupling `ATVRemoteKit` to UIKit.
public struct RemoteImeFieldTraits: Sendable, Equatable {
    public enum KeyboardKind: Sendable, Equatable {
        case `default`
        case url
        case emailAddress
        case numberPad
        case decimalPad
        case numbersAndPunctuation
        case phonePad
    }

    public enum ReturnKeyKind: Sendable, Equatable {
        case send
        case go
        case search
        case next
        case done
    }

    public enum AutocapitalizationKind: Sendable, Equatable {
        case none
        case words
        case sentences
        case allCharacters
    }

    public let keyboardKind: KeyboardKind
    public let returnKeyKind: ReturnKeyKind
    public let autocapitalization: AutocapitalizationKind
    public let disableAutocorrection: Bool
    public let isSecure: Bool
    public let hintText: String

    // Android android.text.InputType constants
    private static let typeMaskClass: Int32 = 0x0000_000F
    private static let typeMaskVariation: Int32 = 0x0000_0FF0
    private static let typeClassText: Int32 = 0x0000_0001
    private static let typeClassNumber: Int32 = 0x0000_0002
    private static let typeClassPhone: Int32 = 0x0000_0003
    private static let typeClassDatetime: Int32 = 0x0000_0004

    private static let typeTextVariationUri: Int32 = 0x0000_0010
    private static let typeTextVariationEmailAddress: Int32 = 0x0000_0020
    private static let typeTextVariationPassword: Int32 = 0x0000_0080
    private static let typeTextVariationVisiblePassword: Int32 = 0x0000_0090
    private static let typeTextVariationWebEmailAddress: Int32 = 0x0000_00D0
    private static let typeTextVariationWebPassword: Int32 = 0x0000_00E0

    private static let typeNumberVariationPassword: Int32 = 0x0000_0010
    private static let typeNumberFlagSigned: Int32 = 0x0000_1000
    private static let typeNumberFlagDecimal: Int32 = 0x0000_2000

    private static let typeTextFlagCapCharacters: Int32 = 0x0000_1000
    private static let typeTextFlagCapWords: Int32 = 0x0000_2000
    private static let typeTextFlagCapSentences: Int32 = 0x0000_4000
    private static let typeTextFlagNoSuggestions: Int32 = 0x0008_0000

    // Android android.view.inputmethod.EditorInfo action constants
    private static let imeMaskAction: Int32 = 0x0000_00FF
    private static let imeActionGo: Int32 = 2
    private static let imeActionSearch: Int32 = 3
    private static let imeActionSend: Int32 = 4
    private static let imeActionNext: Int32 = 5
    private static let imeActionDone: Int32 = 6

    public init(inputType: Int32, imeOptions: Int32, hintText: String) {
        let inputClass = inputType & Self.typeMaskClass
        let variation = inputType & Self.typeMaskVariation

        var keyboardKind: KeyboardKind = .default
        var isSecure = false
        var disableAutocorrection = false
        var autocapitalization: AutocapitalizationKind = .sentences

        switch inputClass {
        case Self.typeClassNumber:
            isSecure = (variation == Self.typeNumberVariationPassword)
            disableAutocorrection = true
            autocapitalization = .none
            if (inputType & Self.typeNumberFlagSigned) != 0 {
                keyboardKind = .numbersAndPunctuation
            } else if (inputType & Self.typeNumberFlagDecimal) != 0 {
                keyboardKind = .decimalPad
            } else {
                keyboardKind = .numberPad
            }

        case Self.typeClassPhone:
            keyboardKind = .phonePad
            disableAutocorrection = true
            autocapitalization = .none

        case Self.typeClassDatetime:
            keyboardKind = .numbersAndPunctuation
            disableAutocorrection = true
            autocapitalization = .none

        case Self.typeClassText:
            switch variation {
            case Self.typeTextVariationUri:
                keyboardKind = .url
                disableAutocorrection = true
                autocapitalization = .none
            case Self.typeTextVariationEmailAddress, Self.typeTextVariationWebEmailAddress:
                keyboardKind = .emailAddress
                disableAutocorrection = true
                autocapitalization = .none
            case Self.typeTextVariationPassword, Self.typeTextVariationWebPassword:
                isSecure = true
                disableAutocorrection = true
                autocapitalization = .none
            case Self.typeTextVariationVisiblePassword:
                disableAutocorrection = true
                autocapitalization = .none
            default:
                if (inputType & Self.typeTextFlagCapCharacters) != 0 {
                    autocapitalization = .allCharacters
                } else if (inputType & Self.typeTextFlagCapWords) != 0 {
                    autocapitalization = .words
                } else if (inputType & Self.typeTextFlagCapSentences) != 0 {
                    autocapitalization = .sentences
                } else {
                    autocapitalization = .none
                }
                if (inputType & Self.typeTextFlagNoSuggestions) != 0 {
                    disableAutocorrection = true
                }
            }

        default:
            autocapitalization = .none
        }

        let action = imeOptions & Self.imeMaskAction
        let returnKeyKind: ReturnKeyKind = switch action {
        case Self.imeActionGo: .go
        case Self.imeActionSearch: .search
        case Self.imeActionSend: .send
        case Self.imeActionNext: .next
        case Self.imeActionDone: .done
        default: .send
        }

        self.keyboardKind = keyboardKind
        self.returnKeyKind = returnKeyKind
        self.autocapitalization = autocapitalization
        self.disableAutocorrection = disableAutocorrection
        self.isSecure = isSecure
        self.hintText = hintText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
