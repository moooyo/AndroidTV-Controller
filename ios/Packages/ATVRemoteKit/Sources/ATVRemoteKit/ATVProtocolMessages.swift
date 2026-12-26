import Foundation

// MARK: - Pairing Protocol Messages (protocol/atvremote2/pairing.proto)

public struct PairingRequest: ProtoMessage {
    public var serviceName: String
    public var clientName: String

    public init(serviceName: String, clientName: String) {
        self.serviceName = serviceName
        self.clientName = clientName
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeString(serviceName, fieldNumber: 1)
        encoder.writeString(clientName, fieldNumber: 2)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var serviceName = ""
        var clientName = ""
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited): serviceName = try decoder.readString()
            case (2, .lengthDelimited): clientName = try decoder.readString()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.serviceName = serviceName
        self.clientName = clientName
    }
}

public struct PairingRequestAck: ProtoMessage {
    public var serverName: String

    public init(serverName: String) {
        self.serverName = serverName
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeString(serverName, fieldNumber: 1)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var serverName = ""
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited): serverName = try decoder.readString()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.serverName = serverName
    }
}

public struct PairingEncoding: ProtoMessage {
    public enum EncodingType: Int32, Sendable, Equatable {
        case unknown = 0
        case alphanumeric = 1
        case numeric = 2
        case hexadecimal = 3
        case qrCode = 4
    }

    public var type: EncodingType
    public var symbolLength: UInt32

    public init(type: EncodingType, symbolLength: UInt32) {
        self.type = type
        self.symbolLength = symbolLength
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(type.rawValue, fieldNumber: 1)
        encoder.writeUInt32(symbolLength, fieldNumber: 2)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var type: EncodingType = .unknown
        var symbolLength: UInt32 = 0
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): type = EncodingType(rawValue: try decoder.readInt32()) ?? .unknown
            case (2, .varint): symbolLength = try decoder.readUInt32()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.type = type
        self.symbolLength = symbolLength
    }
}

public enum PairingRoleType: Int32, Sendable, Equatable {
    case unknown = 0
    case input = 1
    case output = 2
}

public struct PairingOption: ProtoMessage {
    public var inputEncodings: [PairingEncoding]
    public var outputEncodings: [PairingEncoding]
    public var preferredRole: PairingRoleType

    public init(
        inputEncodings: [PairingEncoding] = [],
        outputEncodings: [PairingEncoding] = [],
        preferredRole: PairingRoleType = .unknown
    ) {
        self.inputEncodings = inputEncodings
        self.outputEncodings = outputEncodings
        self.preferredRole = preferredRole
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        for enc in inputEncodings {
            encoder.writeMessage(enc.encode(), fieldNumber: 1)
        }
        for enc in outputEncodings {
            encoder.writeMessage(enc.encode(), fieldNumber: 2)
        }
        encoder.writeInt32(preferredRole.rawValue, fieldNumber: 3)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var inputEncodings: [PairingEncoding] = []
        var outputEncodings: [PairingEncoding] = []
        var preferredRole: PairingRoleType = .unknown
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited):
                inputEncodings.append(try PairingEncoding(decoding: try decoder.readBytes()))
            case (2, .lengthDelimited):
                outputEncodings.append(try PairingEncoding(decoding: try decoder.readBytes()))
            case (3, .varint):
                preferredRole = PairingRoleType(rawValue: try decoder.readInt32()) ?? .unknown
            default:
                try decoder.skipField(wireType: wire)
            }
        }
        self.inputEncodings = inputEncodings
        self.outputEncodings = outputEncodings
        self.preferredRole = preferredRole
    }
}

public struct PairingConfiguration: ProtoMessage {
    public var encoding: PairingEncoding?
    public var clientRole: PairingRoleType

    public init(encoding: PairingEncoding? = nil, clientRole: PairingRoleType = .input) {
        self.encoding = encoding
        self.clientRole = clientRole
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        if let encoding {
            encoder.writeMessage(encoding.encode(), fieldNumber: 1)
        }
        encoder.writeInt32(clientRole.rawValue, fieldNumber: 2)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var encoding: PairingEncoding?
        var clientRole: PairingRoleType = .unknown
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited):
                encoding = try PairingEncoding(decoding: try decoder.readBytes())
            case (2, .varint):
                clientRole = PairingRoleType(rawValue: try decoder.readInt32()) ?? .unknown
            default:
                try decoder.skipField(wireType: wire)
            }
        }
        self.encoding = encoding
        self.clientRole = clientRole
    }
}

public struct PairingConfigurationAck: ProtoMessage {
    public init() {}

    public func encode() -> Data { Data() }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        while let (_, wire) = try decoder.readTag() {
            try decoder.skipField(wireType: wire)
        }
    }
}

public struct PairingSecret: ProtoMessage {
    public var secret: Data

    public init(secret: Data) {
        self.secret = secret
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeBytes(secret, fieldNumber: 1)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var secret = Data()
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited): secret = try decoder.readBytes()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.secret = secret
    }
}

public struct PairingSecretAck: ProtoMessage {
    public var secret: Data

    public init(secret: Data) {
        self.secret = secret
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeBytes(secret, fieldNumber: 1)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var secret = Data()
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited): secret = try decoder.readBytes()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.secret = secret
    }
}

public struct PairingMessage: ProtoMessage {
    public enum Status: Int32, Sendable, Equatable {
        case unknown = 0
        case ok = 200
        case error = 400
        case badConfiguration = 401
        case badSecret = 402
    }

    public var protocolVersion: Int32
    public var status: Status
    public var requestCase: Int32?

    public var pairingRequest: PairingRequest?
    public var pairingRequestAck: PairingRequestAck?
    public var pairingOption: PairingOption?
    public var pairingConfiguration: PairingConfiguration?
    public var pairingConfigurationAck: PairingConfigurationAck?
    public var pairingSecret: PairingSecret?
    public var pairingSecretAck: PairingSecretAck?

    public init(
        protocolVersion: Int32 = 2,
        status: Status = .ok,
        requestCase: Int32? = nil,
        pairingRequest: PairingRequest? = nil,
        pairingRequestAck: PairingRequestAck? = nil,
        pairingOption: PairingOption? = nil,
        pairingConfiguration: PairingConfiguration? = nil,
        pairingConfigurationAck: PairingConfigurationAck? = nil,
        pairingSecret: PairingSecret? = nil,
        pairingSecretAck: PairingSecretAck? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.status = status
        self.requestCase = requestCase
        self.pairingRequest = pairingRequest
        self.pairingRequestAck = pairingRequestAck
        self.pairingOption = pairingOption
        self.pairingConfiguration = pairingConfiguration
        self.pairingConfigurationAck = pairingConfigurationAck
        self.pairingSecret = pairingSecret
        self.pairingSecretAck = pairingSecretAck
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(protocolVersion, fieldNumber: 1)
        encoder.writeInt32(status.rawValue, fieldNumber: 2)
        if let requestCase {
            encoder.writeInt32(requestCase, fieldNumber: 3)
        }
        if let pairingRequest {
            encoder.writeMessage(pairingRequest.encode(), fieldNumber: 10)
        }
        if let pairingRequestAck {
            encoder.writeMessage(pairingRequestAck.encode(), fieldNumber: 11)
        }
        if let pairingOption {
            encoder.writeMessage(pairingOption.encode(), fieldNumber: 20)
        }
        if let pairingConfiguration {
            encoder.writeMessage(pairingConfiguration.encode(), fieldNumber: 30)
        }
        if let pairingConfigurationAck {
            encoder.writeMessage(pairingConfigurationAck.encode(), fieldNumber: 31)
        }
        if let pairingSecret {
            encoder.writeMessage(pairingSecret.encode(), fieldNumber: 40)
        }
        if let pairingSecretAck {
            encoder.writeMessage(pairingSecretAck.encode(), fieldNumber: 41)
        }
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var protocolVersion: Int32 = 0
        var status: Status = .unknown
        var requestCase: Int32?
        var pairingRequest: PairingRequest?
        var pairingRequestAck: PairingRequestAck?
        var pairingOption: PairingOption?
        var pairingConfiguration: PairingConfiguration?
        var pairingConfigurationAck: PairingConfigurationAck?
        var pairingSecret: PairingSecret?
        var pairingSecretAck: PairingSecretAck?

        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint):
                protocolVersion = try decoder.readInt32()
            case (2, .varint):
                status = Status(rawValue: try decoder.readInt32()) ?? .unknown
            case (3, .varint):
                requestCase = try decoder.readInt32()
            case (10, .lengthDelimited):
                pairingRequest = try PairingRequest(decoding: try decoder.readBytes())
            case (11, .lengthDelimited):
                pairingRequestAck = try PairingRequestAck(decoding: try decoder.readBytes())
            case (20, .lengthDelimited):
                pairingOption = try PairingOption(decoding: try decoder.readBytes())
            case (30, .lengthDelimited):
                pairingConfiguration = try PairingConfiguration(decoding: try decoder.readBytes())
            case (31, .lengthDelimited):
                pairingConfigurationAck = try PairingConfigurationAck(decoding: try decoder.readBytes())
            case (40, .lengthDelimited):
                pairingSecret = try PairingSecret(decoding: try decoder.readBytes())
            case (41, .lengthDelimited):
                pairingSecretAck = try PairingSecretAck(decoding: try decoder.readBytes())
            default:
                try decoder.skipField(wireType: wire)
            }
        }

        self.protocolVersion = protocolVersion
        self.status = status
        self.requestCase = requestCase
        self.pairingRequest = pairingRequest
        self.pairingRequestAck = pairingRequestAck
        self.pairingOption = pairingOption
        self.pairingConfiguration = pairingConfiguration
        self.pairingConfigurationAck = pairingConfigurationAck
        self.pairingSecret = pairingSecret
        self.pairingSecretAck = pairingSecretAck
    }
}

// MARK: - Remote Control Protocol Messages (protocol/atvremote2/remote.proto)

public enum RemoteDirection: Int32, Sendable, Equatable {
    case unknown = 0
    case startLong = 1
    case endLong = 2
    case short = 3
}

public enum RemoteKeyCode: Int32, Sendable, Equatable, CaseIterable {
    case unknown = 0
    case home = 3
    case back = 4
    case dpadUp = 19
    case dpadDown = 20
    case dpadLeft = 21
    case dpadRight = 22
    case dpadCenter = 23
    case volumeUp = 24
    case volumeDown = 25
    case power = 26
    case enter = 66
    case del = 67
    case menu = 82
    case search = 84
    case mediaPlayPause = 85
    case mediaStop = 86
    case mediaNext = 87
    case mediaPrevious = 88
    case mediaRewind = 89
    case mediaFastForward = 90
    case mute = 91
    case mediaPlay = 126
    case mediaPause = 127
    case volumeMute = 164
    case guide = 172
    case captions = 175
    case settings = 176
    case tvInput = 178
    case sleep = 223
    case wakeup = 224
    case pairing = 225
}

public struct RemoteDeviceInfo: ProtoMessage {
    public var model: String
    public var vendor: String
    public var unknown1: Int32
    public var unknown2: String
    public var packageName: String
    public var appVersion: String

    public init(
        model: String = "",
        vendor: String = "",
        unknown1: Int32 = 1,
        unknown2: String = "1",
        packageName: String = "",
        appVersion: String = ""
    ) {
        self.model = model
        self.vendor = vendor
        self.unknown1 = unknown1
        self.unknown2 = unknown2
        self.packageName = packageName
        self.appVersion = appVersion
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeString(model, fieldNumber: 1)
        encoder.writeString(vendor, fieldNumber: 2)
        encoder.writeInt32(unknown1, fieldNumber: 3)
        encoder.writeString(unknown2, fieldNumber: 4)
        encoder.writeString(packageName, fieldNumber: 5)
        encoder.writeString(appVersion, fieldNumber: 6)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var model = ""
        var vendor = ""
        var unknown1: Int32 = 0
        var unknown2 = ""
        var packageName = ""
        var appVersion = ""
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited): model = try decoder.readString()
            case (2, .lengthDelimited): vendor = try decoder.readString()
            case (3, .varint): unknown1 = try decoder.readInt32()
            case (4, .lengthDelimited): unknown2 = try decoder.readString()
            case (5, .lengthDelimited): packageName = try decoder.readString()
            case (6, .lengthDelimited): appVersion = try decoder.readString()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.model = model
        self.vendor = vendor
        self.unknown1 = unknown1
        self.unknown2 = unknown2
        self.packageName = packageName
        self.appVersion = appVersion
    }
}

public struct RemoteConfigure: ProtoMessage {
    public var code1: Int32
    public var deviceInfo: RemoteDeviceInfo?

    public init(code1: Int32 = 622, deviceInfo: RemoteDeviceInfo? = nil) {
        self.code1 = code1
        self.deviceInfo = deviceInfo
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(code1, fieldNumber: 1)
        if let deviceInfo {
            encoder.writeMessage(deviceInfo.encode(), fieldNumber: 2)
        }
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var code1: Int32 = 0
        var deviceInfo: RemoteDeviceInfo?
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): code1 = try decoder.readInt32()
            case (2, .lengthDelimited): deviceInfo = try RemoteDeviceInfo(decoding: try decoder.readBytes())
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.code1 = code1
        self.deviceInfo = deviceInfo
    }
}

public struct RemoteSetActive: ProtoMessage {
    public var active: Int32

    public init(active: Int32) {
        self.active = active
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(active, fieldNumber: 1)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var active: Int32 = 0
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): active = try decoder.readInt32()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.active = active
    }
}

/// Indirect value wrapper enabling recursive `RemoteError -> RemoteMessage`.
public final class IndirectBox<Value: Sendable & Equatable>: Sendable, Equatable {
    public let value: Value

    public init(_ value: Value) {
        self.value = value
    }

    public static func == (lhs: IndirectBox<Value>, rhs: IndirectBox<Value>) -> Bool {
        lhs.value == rhs.value
    }
}

public struct RemoteError: ProtoMessage {
    public var value: Bool
    public var messageBox: IndirectBox<RemoteMessage>?

    public var message: RemoteMessage? {
        get { messageBox?.value }
        set { messageBox = newValue.map(IndirectBox.init) }
    }

    public init(value: Bool = false, message: RemoteMessage? = nil) {
        self.value = value
        self.messageBox = message.map(IndirectBox.init)
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeBool(value, fieldNumber: 1)
        if let message = messageBox?.value {
            encoder.writeMessage(message.encode(), fieldNumber: 2)
        }
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var value = false
        var messageBox: IndirectBox<RemoteMessage>?
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): value = try decoder.readBool()
            case (2, .lengthDelimited):
                messageBox = IndirectBox(try RemoteMessage(decoding: try decoder.readBytes()))
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.value = value
        self.messageBox = messageBox
    }
}

public struct RemotePingRequest: ProtoMessage {
    public var val1: Int32

    public init(val1: Int32) {
        self.val1 = val1
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(val1, fieldNumber: 1)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var val1: Int32 = 0
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): val1 = try decoder.readInt32()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.val1 = val1
    }
}

public struct RemotePingResponse: ProtoMessage {
    public var val1: Int32

    public init(val1: Int32) {
        self.val1 = val1
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(val1, fieldNumber: 1)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var val1: Int32 = 0
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): val1 = try decoder.readInt32()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.val1 = val1
    }
}

public struct RemoteKeyInject: ProtoMessage {
    public var keyCode: RemoteKeyCode
    public var direction: RemoteDirection

    public init(keyCode: RemoteKeyCode, direction: RemoteDirection = .short) {
        self.keyCode = keyCode
        self.direction = direction
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(keyCode.rawValue, fieldNumber: 1)
        encoder.writeInt32(direction.rawValue, fieldNumber: 2)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var keyCode: RemoteKeyCode = .unknown
        var direction: RemoteDirection = .unknown
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): keyCode = RemoteKeyCode(rawValue: try decoder.readInt32()) ?? .unknown
            case (2, .varint): direction = RemoteDirection(rawValue: try decoder.readInt32()) ?? .unknown
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.keyCode = keyCode
        self.direction = direction
    }
}

public struct RemoteAppInfo: ProtoMessage {
    public var counter: Int32
    public var inputType: Int32
    public var imeOptions: Int32
    public var privateImeOptions: String
    public var actionLabel: String
    public var actionId: Int32
    public var initialSelStart: Int32
    public var initialSelEnd: Int32
    public var initialCapsMode: Int32
    public var hintText: String
    public var label: String
    public var appPackage: String
    public var fieldId: Int32
    public var fieldName: String

    public init(
        counter: Int32 = 0,
        inputType: Int32 = 0,
        imeOptions: Int32 = 0,
        privateImeOptions: String = "",
        actionLabel: String = "",
        actionId: Int32 = 0,
        initialSelStart: Int32 = 0,
        initialSelEnd: Int32 = 0,
        initialCapsMode: Int32 = 0,
        hintText: String = "",
        label: String = "",
        appPackage: String = "",
        fieldId: Int32 = 0,
        fieldName: String = ""
    ) {
        self.counter = counter
        self.inputType = inputType
        self.imeOptions = imeOptions
        self.privateImeOptions = privateImeOptions
        self.actionLabel = actionLabel
        self.actionId = actionId
        self.initialSelStart = initialSelStart
        self.initialSelEnd = initialSelEnd
        self.initialCapsMode = initialCapsMode
        self.hintText = hintText
        self.label = label
        self.appPackage = appPackage
        self.fieldId = fieldId
        self.fieldName = fieldName
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(counter, fieldNumber: 1)
        encoder.writeInt32(inputType, fieldNumber: 2)
        encoder.writeInt32(imeOptions, fieldNumber: 3)
        encoder.writeString(privateImeOptions, fieldNumber: 4)
        encoder.writeString(actionLabel, fieldNumber: 5)
        encoder.writeInt32(actionId, fieldNumber: 6)
        encoder.writeInt32(initialSelStart, fieldNumber: 7)
        encoder.writeInt32(initialSelEnd, fieldNumber: 8)
        encoder.writeInt32(initialCapsMode, fieldNumber: 9)
        encoder.writeString(hintText, fieldNumber: 10)
        encoder.writeString(label, fieldNumber: 11)
        encoder.writeString(appPackage, fieldNumber: 12)
        encoder.writeInt32(fieldId, fieldNumber: 13)
        encoder.writeString(fieldName, fieldNumber: 14)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var counter: Int32 = 0
        var inputType: Int32 = 0
        var imeOptions: Int32 = 0
        var privateImeOptions = ""
        var actionLabel = ""
        var actionId: Int32 = 0
        var initialSelStart: Int32 = 0
        var initialSelEnd: Int32 = 0
        var initialCapsMode: Int32 = 0
        var hintText = ""
        var label = ""
        var appPackage = ""
        var fieldId: Int32 = 0
        var fieldName = ""
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): counter = try decoder.readInt32()
            case (2, .varint): inputType = try decoder.readInt32()
            case (3, .varint): imeOptions = try decoder.readInt32()
            case (4, .lengthDelimited): privateImeOptions = try decoder.readString()
            case (5, .lengthDelimited): actionLabel = try decoder.readString()
            case (6, .varint): actionId = try decoder.readInt32()
            case (7, .varint): initialSelStart = try decoder.readInt32()
            case (8, .varint): initialSelEnd = try decoder.readInt32()
            case (9, .varint): initialCapsMode = try decoder.readInt32()
            case (10, .lengthDelimited): hintText = try decoder.readString()
            case (11, .lengthDelimited): label = try decoder.readString()
            case (12, .lengthDelimited): appPackage = try decoder.readString()
            case (13, .varint): fieldId = try decoder.readInt32()
            case (14, .lengthDelimited): fieldName = try decoder.readString()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.counter = counter
        self.inputType = inputType
        self.imeOptions = imeOptions
        self.privateImeOptions = privateImeOptions
        self.actionLabel = actionLabel
        self.actionId = actionId
        self.initialSelStart = initialSelStart
        self.initialSelEnd = initialSelEnd
        self.initialCapsMode = initialCapsMode
        self.hintText = hintText
        self.label = label
        self.appPackage = appPackage
        self.fieldId = fieldId
        self.fieldName = fieldName
    }
}

public struct RemoteTextFieldStatus: ProtoMessage {
    public var counterField: Int32
    public var value: String
    public var start: Int32
    public var end: Int32
    public var int5: Int32
    public var label: String

    public init(
        counterField: Int32 = 0,
        value: String = "",
        start: Int32 = 0,
        end: Int32 = 0,
        int5: Int32 = 0,
        label: String = ""
    ) {
        self.counterField = counterField
        self.value = value
        self.start = start
        self.end = end
        self.int5 = int5
        self.label = label
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(counterField, fieldNumber: 1)
        encoder.writeString(value, fieldNumber: 2)
        encoder.writeInt32(start, fieldNumber: 3)
        encoder.writeInt32(end, fieldNumber: 4)
        encoder.writeInt32(int5, fieldNumber: 5)
        encoder.writeString(label, fieldNumber: 6)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var counterField: Int32 = 0
        var value = ""
        var start: Int32 = 0
        var end: Int32 = 0
        var int5: Int32 = 0
        var label = ""
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): counterField = try decoder.readInt32()
            case (2, .lengthDelimited): value = try decoder.readString()
            case (3, .varint): start = try decoder.readInt32()
            case (4, .varint): end = try decoder.readInt32()
            case (5, .varint): int5 = try decoder.readInt32()
            case (6, .lengthDelimited): label = try decoder.readString()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.counterField = counterField
        self.value = value
        self.start = start
        self.end = end
        self.int5 = int5
        self.label = label
    }
}

public struct RemoteImeKeyInject: ProtoMessage {
    public var appInfo: RemoteAppInfo?
    public var textFieldStatus: RemoteTextFieldStatus?

    public init(appInfo: RemoteAppInfo? = nil, textFieldStatus: RemoteTextFieldStatus? = nil) {
        self.appInfo = appInfo
        self.textFieldStatus = textFieldStatus
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        if let appInfo {
            encoder.writeMessage(appInfo.encode(), fieldNumber: 1)
        }
        if let textFieldStatus {
            encoder.writeMessage(textFieldStatus.encode(), fieldNumber: 2)
        }
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var appInfo: RemoteAppInfo?
        var textFieldStatus: RemoteTextFieldStatus?
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited): appInfo = try RemoteAppInfo(decoding: try decoder.readBytes())
            case (2, .lengthDelimited): textFieldStatus = try RemoteTextFieldStatus(decoding: try decoder.readBytes())
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.appInfo = appInfo
        self.textFieldStatus = textFieldStatus
    }
}

public struct RemoteImeObject: ProtoMessage {
    public var start: Int32
    public var end: Int32
    public var value: String

    public init(start: Int32 = 0, end: Int32 = 0, value: String = "") {
        self.start = start
        self.end = end
        self.value = value
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(start, fieldNumber: 1)
        encoder.writeInt32(end, fieldNumber: 2)
        encoder.writeString(value, fieldNumber: 3)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var start: Int32 = 0
        var end: Int32 = 0
        var value = ""
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): start = try decoder.readInt32()
            case (2, .varint): end = try decoder.readInt32()
            case (3, .lengthDelimited): value = try decoder.readString()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.start = start
        self.end = end
        self.value = value
    }
}

public struct RemoteImeSelection: ProtoMessage {
    public var start: Int32
    public var end: Int32

    public init(start: Int32 = 0, end: Int32 = 0) {
        self.start = start
        self.end = end
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(start, fieldNumber: 1)
        encoder.writeInt32(end, fieldNumber: 2)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var start: Int32 = 0
        var end: Int32 = 0
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): start = try decoder.readInt32()
            case (2, .varint): end = try decoder.readInt32()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.start = start
        self.end = end
    }
}

public struct RemoteImeAction: ProtoMessage {
    public var action: Int32

    public init(action: Int32 = 0) {
        self.action = action
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(action, fieldNumber: 1)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var action: Int32 = 0
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): action = try decoder.readInt32()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.action = action
    }
}

public struct RemoteEditInfo: ProtoMessage {
    public var selection: RemoteImeSelection?
    public var textFieldStatus: RemoteImeObject?
    public var editorAction: RemoteImeAction?

    public init(
        selection: RemoteImeSelection? = nil,
        textFieldStatus: RemoteImeObject? = nil,
        editorAction: RemoteImeAction? = nil
    ) {
        self.selection = selection
        self.textFieldStatus = textFieldStatus
        self.editorAction = editorAction
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        if let selection {
            encoder.writeMessage(selection.encode(), fieldNumber: 1)
        } else if let textFieldStatus {
            encoder.writeMessage(textFieldStatus.encode(), fieldNumber: 2)
        } else if let editorAction {
            encoder.writeMessage(editorAction.encode(), fieldNumber: 5)
        }
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var selection: RemoteImeSelection?
        var textFieldStatus: RemoteImeObject?
        var editorAction: RemoteImeAction?
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited): selection = try RemoteImeSelection(decoding: try decoder.readBytes())
            case (2, .lengthDelimited): textFieldStatus = try RemoteImeObject(decoding: try decoder.readBytes())
            case (5, .lengthDelimited): editorAction = try RemoteImeAction(decoding: try decoder.readBytes())
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.selection = selection
        self.textFieldStatus = textFieldStatus
        self.editorAction = editorAction
    }
}

public struct RemoteImeBatchEdit: ProtoMessage {
    public var imeCounter: Int32
    public var fieldCounter: Int32
    public var editInfo: [RemoteEditInfo]

    public init(imeCounter: Int32 = 0, fieldCounter: Int32 = 0, editInfo: [RemoteEditInfo] = []) {
        self.imeCounter = imeCounter
        self.fieldCounter = fieldCounter
        self.editInfo = editInfo
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(imeCounter, fieldNumber: 1)
        encoder.writeInt32(fieldCounter, fieldNumber: 2)
        for edit in editInfo {
            encoder.writeMessage(edit.encode(), fieldNumber: 3)
        }
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var imeCounter: Int32 = 0
        var fieldCounter: Int32 = 0
        var editInfo: [RemoteEditInfo] = []
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): imeCounter = try decoder.readInt32()
            case (2, .varint): fieldCounter = try decoder.readInt32()
            case (3, .lengthDelimited): editInfo.append(try RemoteEditInfo(decoding: try decoder.readBytes()))
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.imeCounter = imeCounter
        self.fieldCounter = fieldCounter
        self.editInfo = editInfo
    }
}

public struct RemoteImeShowWindow: ProtoMessage {
    public var shown: Bool
    public var val2: Int32

    public init(shown: Bool = false, val2: Int32 = 0) {
        self.shown = shown
        self.val2 = val2
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeBool(shown, fieldNumber: 1)
        encoder.writeInt32(val2, fieldNumber: 2)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var shown = false
        var val2: Int32 = 0
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): shown = try decoder.readBool()
            case (2, .varint): val2 = try decoder.readInt32()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.shown = shown
        self.val2 = val2
    }
}

public struct RemoteImeTextFieldUpdate: ProtoMessage {
    public var isFromThisClient: Bool
    public var textFieldStatus: RemoteTextFieldStatus?

    public init(isFromThisClient: Bool = false, textFieldStatus: RemoteTextFieldStatus? = nil) {
        self.isFromThisClient = isFromThisClient
        self.textFieldStatus = textFieldStatus
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeBool(isFromThisClient, fieldNumber: 1)
        if let textFieldStatus {
            encoder.writeMessage(textFieldStatus.encode(), fieldNumber: 2)
        }
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var isFromThisClient = false
        var status: RemoteTextFieldStatus?
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): isFromThisClient = try decoder.readBool()
            case (2, .lengthDelimited): status = try RemoteTextFieldStatus(decoding: try decoder.readBytes())
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.isFromThisClient = isFromThisClient
        self.textFieldStatus = status
    }
}

public struct RemoteImeCompletion: ProtoMessage {
    public var id: Int64
    public var position: Int32
    public var text: String
    public var label: String

    public var displayText: String {
        !label.isEmpty ? label : text
    }

    public var commitText: String {
        !text.isEmpty ? text : label
    }

    public init(id: Int64 = 0, position: Int32 = 0, text: String = "", label: String = "") {
        self.id = id
        self.position = position
        self.text = text
        self.label = label
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt64(id, fieldNumber: 1)
        encoder.writeInt32(position, fieldNumber: 2)
        encoder.writeString(text, fieldNumber: 3)
        encoder.writeString(label, fieldNumber: 4)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var id: Int64 = 0
        var position: Int32 = 0
        var text = ""
        var label = ""
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): id = try decoder.readInt64()
            case (2, .varint): position = try decoder.readInt32()
            case (3, .lengthDelimited): text = try decoder.readString()
            case (4, .lengthDelimited): label = try decoder.readString()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.id = id
        self.position = position
        self.text = text
        self.label = label
    }
}

public struct RemoteImeCompletions: ProtoMessage {
    public var counter: Int32
    public var completions: [RemoteImeCompletion]

    public init(counter: Int32 = 0, completions: [RemoteImeCompletion] = []) {
        self.counter = counter
        self.completions = completions
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeInt32(counter, fieldNumber: 1)
        for item in completions {
            encoder.writeMessage(item.encode(), fieldNumber: 2)
        }
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var counter: Int32 = 0
        var completions: [RemoteImeCompletion] = []
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): counter = try decoder.readInt32()
            case (2, .lengthDelimited): completions.append(try RemoteImeCompletion(decoding: try decoder.readBytes()))
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.counter = counter
        self.completions = completions
    }
}

public struct RemoteStart: ProtoMessage {
    public var started: Bool

    public init(started: Bool) {
        self.started = started
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeBool(started, fieldNumber: 1)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var started = false
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): started = try decoder.readBool()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.started = started
    }
}

public struct RemoteSetVolumeLevel: ProtoMessage {
    public var unknown1: UInt32
    public var unknown2: UInt32
    public var playerModel: String
    public var unknown4: UInt32
    public var unknown5: UInt32
    public var volumeMax: UInt32
    public var volumeLevel: UInt32
    public var volumeMuted: Bool

    public init(
        unknown1: UInt32 = 0,
        unknown2: UInt32 = 0,
        playerModel: String = "",
        unknown4: UInt32 = 0,
        unknown5: UInt32 = 0,
        volumeMax: UInt32 = 0,
        volumeLevel: UInt32 = 0,
        volumeMuted: Bool = false
    ) {
        self.unknown1 = unknown1
        self.unknown2 = unknown2
        self.playerModel = playerModel
        self.unknown4 = unknown4
        self.unknown5 = unknown5
        self.volumeMax = volumeMax
        self.volumeLevel = volumeLevel
        self.volumeMuted = volumeMuted
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeUInt32(unknown1, fieldNumber: 1)
        encoder.writeUInt32(unknown2, fieldNumber: 2)
        encoder.writeString(playerModel, fieldNumber: 3)
        encoder.writeUInt32(unknown4, fieldNumber: 4)
        encoder.writeUInt32(unknown5, fieldNumber: 5)
        encoder.writeUInt32(volumeMax, fieldNumber: 6)
        encoder.writeUInt32(volumeLevel, fieldNumber: 7)
        encoder.writeBool(volumeMuted, fieldNumber: 8)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var unknown1: UInt32 = 0
        var unknown2: UInt32 = 0
        var playerModel = ""
        var unknown4: UInt32 = 0
        var unknown5: UInt32 = 0
        var volumeMax: UInt32 = 0
        var volumeLevel: UInt32 = 0
        var volumeMuted = false
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .varint): unknown1 = try decoder.readUInt32()
            case (2, .varint): unknown2 = try decoder.readUInt32()
            case (3, .lengthDelimited): playerModel = try decoder.readString()
            case (4, .varint): unknown4 = try decoder.readUInt32()
            case (5, .varint): unknown5 = try decoder.readUInt32()
            case (6, .varint): volumeMax = try decoder.readUInt32()
            case (7, .varint): volumeLevel = try decoder.readUInt32()
            case (8, .varint): volumeMuted = try decoder.readBool()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.unknown1 = unknown1
        self.unknown2 = unknown2
        self.playerModel = playerModel
        self.unknown4 = unknown4
        self.unknown5 = unknown5
        self.volumeMax = volumeMax
        self.volumeLevel = volumeLevel
        self.volumeMuted = volumeMuted
    }
}

public struct RemoteAdjustVolumeLevel: ProtoMessage {
    public init() {}

    public func encode() -> Data { Data() }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        while let (_, wire) = try decoder.readTag() {
            try decoder.skipField(wireType: wire)
        }
    }
}

public struct RemoteAppLinkLaunchRequest: ProtoMessage {
    public var appLink: String

    public init(appLink: String) {
        self.appLink = appLink
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        encoder.writeString(appLink, fieldNumber: 1)
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var appLink = ""
        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited): appLink = try decoder.readString()
            default: try decoder.skipField(wireType: wire)
            }
        }
        self.appLink = appLink
    }
}

public struct RemoteMessage: ProtoMessage {
    public var remoteConfigure: RemoteConfigure?
    public var remoteSetActive: RemoteSetActive?
    public var remoteError: RemoteError?
    public var remotePingRequest: RemotePingRequest?
    public var remotePingResponse: RemotePingResponse?
    public var remoteKeyInject: RemoteKeyInject?
    public var remoteImeKeyInject: RemoteImeKeyInject?
    /// Outgoing Client -> TV field 21 batch edit.
    public var remoteImeBatchEdit: RemoteImeBatchEdit?
    /// Incoming TV -> Client field 21 IME window visibility state.
    public var remoteImeShowWindow: RemoteImeShowWindow?
    /// Incoming TV -> Client field 22 text field content & counter update.
    public var remoteImeTextFieldUpdate: RemoteImeTextFieldUpdate?
    /// Incoming TV -> Client field 23 selection range update.
    public var remoteImeSelectionUpdate: RemoteImeSelection?
    /// Incoming TV -> Client field 29 IME completion suggestions.
    public var remoteImeCompletions: RemoteImeCompletions?
    public var remoteStart: RemoteStart?
    public var remoteSetVolumeLevel: RemoteSetVolumeLevel?
    public var remoteAdjustVolumeLevel: RemoteAdjustVolumeLevel?
    public var remoteAppLinkLaunchRequest: RemoteAppLinkLaunchRequest?

    public init(
        remoteConfigure: RemoteConfigure? = nil,
        remoteSetActive: RemoteSetActive? = nil,
        remoteError: RemoteError? = nil,
        remotePingRequest: RemotePingRequest? = nil,
        remotePingResponse: RemotePingResponse? = nil,
        remoteKeyInject: RemoteKeyInject? = nil,
        remoteImeKeyInject: RemoteImeKeyInject? = nil,
        remoteImeBatchEdit: RemoteImeBatchEdit? = nil,
        remoteImeShowWindow: RemoteImeShowWindow? = nil,
        remoteImeTextFieldUpdate: RemoteImeTextFieldUpdate? = nil,
        remoteImeSelectionUpdate: RemoteImeSelection? = nil,
        remoteImeCompletions: RemoteImeCompletions? = nil,
        remoteStart: RemoteStart? = nil,
        remoteSetVolumeLevel: RemoteSetVolumeLevel? = nil,
        remoteAdjustVolumeLevel: RemoteAdjustVolumeLevel? = nil,
        remoteAppLinkLaunchRequest: RemoteAppLinkLaunchRequest? = nil
    ) {
        self.remoteConfigure = remoteConfigure
        self.remoteSetActive = remoteSetActive
        self.remoteError = remoteError
        self.remotePingRequest = remotePingRequest
        self.remotePingResponse = remotePingResponse
        self.remoteKeyInject = remoteKeyInject
        self.remoteImeKeyInject = remoteImeKeyInject
        self.remoteImeBatchEdit = remoteImeBatchEdit
        self.remoteImeShowWindow = remoteImeShowWindow
        self.remoteImeTextFieldUpdate = remoteImeTextFieldUpdate
        self.remoteImeSelectionUpdate = remoteImeSelectionUpdate
        self.remoteImeCompletions = remoteImeCompletions
        self.remoteStart = remoteStart
        self.remoteSetVolumeLevel = remoteSetVolumeLevel
        self.remoteAdjustVolumeLevel = remoteAdjustVolumeLevel
        self.remoteAppLinkLaunchRequest = remoteAppLinkLaunchRequest
    }

    public func encode() -> Data {
        var encoder = ProtoEncoder()
        if let remoteConfigure {
            encoder.writeMessage(remoteConfigure.encode(), fieldNumber: 1)
        }
        if let remoteSetActive {
            encoder.writeMessage(remoteSetActive.encode(), fieldNumber: 2)
        }
        if let remoteError {
            encoder.writeMessage(remoteError.encode(), fieldNumber: 3)
        }
        if let remotePingRequest {
            encoder.writeMessage(remotePingRequest.encode(), fieldNumber: 8)
        }
        if let remotePingResponse {
            encoder.writeMessage(remotePingResponse.encode(), fieldNumber: 9)
        }
        if let remoteKeyInject {
            encoder.writeMessage(remoteKeyInject.encode(), fieldNumber: 10)
        }
        if let remoteImeKeyInject {
            encoder.writeMessage(remoteImeKeyInject.encode(), fieldNumber: 20)
        }
        if let remoteImeBatchEdit {
            encoder.writeMessage(remoteImeBatchEdit.encode(), fieldNumber: 21)
        } else if let remoteImeShowWindow {
            encoder.writeMessage(remoteImeShowWindow.encode(), fieldNumber: 21)
        }
        if let remoteImeTextFieldUpdate {
            encoder.writeMessage(remoteImeTextFieldUpdate.encode(), fieldNumber: 22)
        }
        if let remoteImeSelectionUpdate {
            encoder.writeMessage(remoteImeSelectionUpdate.encode(), fieldNumber: 23)
        }
        if let remoteImeCompletions {
            encoder.writeMessage(remoteImeCompletions.encode(), fieldNumber: 29)
        }
        if let remoteStart {
            encoder.writeMessage(remoteStart.encode(), fieldNumber: 40)
        }
        if let remoteSetVolumeLevel {
            encoder.writeMessage(remoteSetVolumeLevel.encode(), fieldNumber: 50)
        }
        if let remoteAdjustVolumeLevel {
            encoder.writeMessage(remoteAdjustVolumeLevel.encode(), fieldNumber: 51)
        }
        if let remoteAppLinkLaunchRequest {
            encoder.writeMessage(remoteAppLinkLaunchRequest.encode(), fieldNumber: 90)
        }
        return encoder.data
    }

    public init(decoding data: Data) throws {
        var decoder = ProtoDecoder(data: data)
        var remoteConfigure: RemoteConfigure?
        var remoteSetActive: RemoteSetActive?
        var remoteError: RemoteError?
        var remotePingRequest: RemotePingRequest?
        var remotePingResponse: RemotePingResponse?
        var remoteKeyInject: RemoteKeyInject?
        var remoteImeKeyInject: RemoteImeKeyInject?
        var remoteImeShowWindow: RemoteImeShowWindow?
        var remoteImeTextFieldUpdate: RemoteImeTextFieldUpdate?
        var remoteImeSelectionUpdate: RemoteImeSelection?
        var remoteImeCompletions: RemoteImeCompletions?
        var remoteStart: RemoteStart?
        var remoteSetVolumeLevel: RemoteSetVolumeLevel?
        var remoteAdjustVolumeLevel: RemoteAdjustVolumeLevel?
        var remoteAppLinkLaunchRequest: RemoteAppLinkLaunchRequest?

        while let (field, wire) = try decoder.readTag() {
            switch (field, wire) {
            case (1, .lengthDelimited):
                remoteConfigure = try RemoteConfigure(decoding: try decoder.readBytes())
            case (2, .lengthDelimited):
                remoteSetActive = try RemoteSetActive(decoding: try decoder.readBytes())
            case (3, .lengthDelimited):
                remoteError = try RemoteError(decoding: try decoder.readBytes())
            case (8, .lengthDelimited):
                remotePingRequest = try RemotePingRequest(decoding: try decoder.readBytes())
            case (9, .lengthDelimited):
                remotePingResponse = try RemotePingResponse(decoding: try decoder.readBytes())
            case (10, .lengthDelimited):
                remoteKeyInject = try RemoteKeyInject(decoding: try decoder.readBytes())
            case (20, .lengthDelimited):
                remoteImeKeyInject = try RemoteImeKeyInject(decoding: try decoder.readBytes())
            case (21, .lengthDelimited):
                remoteImeShowWindow = try RemoteImeShowWindow(decoding: try decoder.readBytes())
            case (22, .lengthDelimited):
                remoteImeTextFieldUpdate = try RemoteImeTextFieldUpdate(decoding: try decoder.readBytes())
            case (23, .lengthDelimited):
                remoteImeSelectionUpdate = try RemoteImeSelection(decoding: try decoder.readBytes())
            case (29, .lengthDelimited):
                remoteImeCompletions = try RemoteImeCompletions(decoding: try decoder.readBytes())
            case (40, .lengthDelimited):
                remoteStart = try RemoteStart(decoding: try decoder.readBytes())
            case (50, .lengthDelimited):
                remoteSetVolumeLevel = try RemoteSetVolumeLevel(decoding: try decoder.readBytes())
            case (51, .lengthDelimited):
                remoteAdjustVolumeLevel = try RemoteAdjustVolumeLevel(decoding: try decoder.readBytes())
            case (90, .lengthDelimited):
                remoteAppLinkLaunchRequest = try RemoteAppLinkLaunchRequest(decoding: try decoder.readBytes())
            default:
                try decoder.skipField(wireType: wire)
            }
        }

        self.remoteConfigure = remoteConfigure
        self.remoteSetActive = remoteSetActive
        self.remoteError = remoteError
        self.remotePingRequest = remotePingRequest
        self.remotePingResponse = remotePingResponse
        self.remoteKeyInject = remoteKeyInject
        self.remoteImeKeyInject = remoteImeKeyInject
        self.remoteImeBatchEdit = nil
        self.remoteImeShowWindow = remoteImeShowWindow
        self.remoteImeTextFieldUpdate = remoteImeTextFieldUpdate
        self.remoteImeSelectionUpdate = remoteImeSelectionUpdate
        self.remoteImeCompletions = remoteImeCompletions
        self.remoteStart = remoteStart
        self.remoteSetVolumeLevel = remoteSetVolumeLevel
        self.remoteAdjustVolumeLevel = remoteAdjustVolumeLevel
        self.remoteAppLinkLaunchRequest = remoteAppLinkLaunchRequest
    }
}
