import Foundation

/// Protobuf binary wire types supported by Android TV Remote Protocol v2.
public enum ProtoWireType: UInt8, Sendable, Equatable {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case fixed32 = 5
}

/// Errors thrown while encoding, decoding, or deframing Protobuf wire messages.
public enum ProtoWireError: Error, Sendable, Equatable, LocalizedError {
    case unexpectedEOF
    case malformedVarint
    case invalidWireType(UInt8)
    case invalidFieldNumber
    case invalidUTF8
    case frameTooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .unexpectedEOF:
            return "Unexpected end of protobuf stream."
        case .malformedVarint:
            return "Malformed varint exceeded 10 bytes."
        case .invalidWireType(let raw):
            return "Unsupported protobuf wire type \(raw)."
        case .invalidFieldNumber:
            return "Invalid protobuf field number 0."
        case .invalidUTF8:
            return "Invalid UTF-8 string in protobuf payload."
        case .frameTooLarge(let size):
            return "Frame length \(size) exceeded maximum allowed size."
        }
    }
}

/// Minimal Protobuf wire encoder (proto3).
public struct ProtoEncoder: Sendable {
    public private(set) var data: Data

    public init(capacity: Int = 64) {
        self.data = Data(capacity: capacity)
    }

    public mutating func writeVarint(_ value: UInt64) {
        var remaining = value
        while remaining >= 0x80 {
            data.append(UInt8((remaining & 0x7F) | 0x80))
            remaining >>= 7
        }
        data.append(UInt8(remaining))
    }

    public mutating func writeTag(fieldNumber: Int, wireType: ProtoWireType) {
        let tag = (UInt64(fieldNumber) << 3) | UInt64(wireType.rawValue)
        writeVarint(tag)
    }

    public mutating func writeInt32(_ value: Int32, fieldNumber: Int, omitDefault: Bool = true) {
        if omitDefault && value == 0 { return }
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        // Protobuf encodes negative int32 as 10-byte two's complement int64 varint.
        writeVarint(UInt64(bitPattern: Int64(value)))
    }

    public mutating func writeInt64(_ value: Int64, fieldNumber: Int, omitDefault: Bool = true) {
        if omitDefault && value == 0 { return }
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(UInt64(bitPattern: value))
    }

    public mutating func writeUInt32(_ value: UInt32, fieldNumber: Int, omitDefault: Bool = true) {
        if omitDefault && value == 0 { return }
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(UInt64(value))
    }

    public mutating func writeBool(_ value: Bool, fieldNumber: Int, omitDefault: Bool = true) {
        if omitDefault && !value { return }
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(value ? 1 : 0)
    }

    public mutating func writeString(_ value: String, fieldNumber: Int, omitDefault: Bool = true) {
        if omitDefault && value.isEmpty { return }
        writeBytes(Data(value.utf8), fieldNumber: fieldNumber, omitDefault: false)
    }

    public mutating func writeBytes(_ value: Data, fieldNumber: Int, omitDefault: Bool = true) {
        if omitDefault && value.isEmpty { return }
        writeTag(fieldNumber: fieldNumber, wireType: .lengthDelimited)
        writeVarint(UInt64(value.count))
        data.append(value)
    }

    /// Writes an embedded submessage unconditionally (preserving presence even when empty).
    public mutating func writeMessage(_ encoded: Data, fieldNumber: Int) {
        writeTag(fieldNumber: fieldNumber, wireType: .lengthDelimited)
        writeVarint(UInt64(encoded.count))
        data.append(encoded)
    }
}

/// Minimal Protobuf wire decoder (proto3).
public struct ProtoDecoder: Sendable {
    private let bytes: [UInt8]
    private var index: Int = 0

    public init(data: Data) {
        self.bytes = Array(data)
    }

    public var isAtEnd: Bool {
        index >= bytes.count
    }

    public mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        for _ in 0..<10 {
            guard index < bytes.count else {
                throw ProtoWireError.unexpectedEOF
            }
            let byte = bytes[index]
            index += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
        }
        throw ProtoWireError.malformedVarint
    }

    public mutating func readTag() throws -> (fieldNumber: Int, wireType: ProtoWireType)? {
        guard !isAtEnd else { return nil }
        let rawTag = try readVarint()
        let wireRaw = UInt8(rawTag & 0x07)
        let fieldNumber = Int(rawTag >> 3)
        guard fieldNumber > 0 else {
            throw ProtoWireError.invalidFieldNumber
        }
        guard let wireType = ProtoWireType(rawValue: wireRaw) else {
            throw ProtoWireError.invalidWireType(wireRaw)
        }
        return (fieldNumber, wireType)
    }

    public mutating func readInt32() throws -> Int32 {
        Int32(truncatingIfNeeded: try readVarint())
    }

    public mutating func readInt64() throws -> Int64 {
        Int64(bitPattern: try readVarint())
    }

    public mutating func readUInt32() throws -> UInt32 {
        UInt32(truncatingIfNeeded: try readVarint())
    }

    public mutating func readBool() throws -> Bool {
        try readVarint() != 0
    }

    public mutating func readBytes() throws -> Data {
        let lengthRaw = try readVarint()
        guard lengthRaw <= UInt64(bytes.count - index) else {
            throw ProtoWireError.unexpectedEOF
        }
        let length = Int(lengthRaw)
        let slice = bytes[index..<(index + length)]
        index += length
        return Data(slice)
    }

    public mutating func readString() throws -> String {
        let raw = try readBytes()
        guard let string = String(data: raw, encoding: .utf8) else {
            throw ProtoWireError.invalidUTF8
        }
        return string
    }

    public mutating func skipField(wireType: ProtoWireType) throws {
        switch wireType {
        case .varint:
            _ = try readVarint()
        case .fixed64:
            guard bytes.count - index >= 8 else { throw ProtoWireError.unexpectedEOF }
            index += 8
        case .lengthDelimited:
            _ = try readBytes()
        case .fixed32:
            guard bytes.count - index >= 4 else { throw ProtoWireError.unexpectedEOF }
            index += 4
        }
    }
}

/// Protocol interface for types that serialize to/from Protobuf wire bytes.
public protocol ProtoMessage: Sendable, Equatable {
    func encode() -> Data
    init(decoding data: Data) throws
}

/// Varint length-prefixed framing used on Android TV Remote Protocol v2 TLS streams.
public enum ProtoFraming {
    public static func encodeFrame(_ payload: Data) -> Data {
        var encoder = ProtoEncoder(capacity: payload.count + 5)
        encoder.writeVarint(UInt64(payload.count))
        var framed = encoder.data
        framed.append(payload)
        return framed
    }
}

/// Accumulates streaming TCP/TLS chunks and extracts complete varint length-prefixed frames.
public struct FrameAccumulator: Sendable {
    public let maxFrameSize: Int
    private var buffer: [UInt8] = []
    private var readOffset: Int = 0

    public init(maxFrameSize: Int = 1_048_576) {
        self.maxFrameSize = maxFrameSize
    }

    public var bufferedByteCount: Int {
        buffer.count - readOffset
    }

    public mutating func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        if readOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            readOffset = 0
        }
        buffer.append(contentsOf: chunk)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
        readOffset = 0
    }

    /// Extracts the next complete frame if available, leaving incomplete bytes buffered.
    public mutating func nextFrame() throws -> Data? {
        let available = buffer.count - readOffset
        guard available > 0 else { return nil }

        var length: UInt64 = 0
        var shift: UInt64 = 0
        var headerLength = 0
        var completeHeader = false

        for i in 0..<min(available, 10) {
            let byte = buffer[readOffset + i]
            // Guard against shift overflow on the 10th byte.
            if i == 9 && byte > 1 {
                throw ProtoWireError.malformedVarint
            }
            length |= UInt64(byte & 0x7F) << shift
            headerLength = i + 1
            if (byte & 0x80) == 0 {
                completeHeader = true
                break
            }
            shift += 7
        }

        if !completeHeader {
            if available >= 10 {
                throw ProtoWireError.malformedVarint
            }
            return nil
        }

        guard length <= UInt64(maxFrameSize) else {
            throw ProtoWireError.frameTooLarge(Int(min(length, UInt64(Int.max))))
        }

        let payloadLength = Int(length)
        let totalLength = headerLength + payloadLength
        guard available >= totalLength else {
            return nil
        }

        let payloadStart = readOffset + headerLength
        let payloadEnd = readOffset + totalLength
        let frame = Data(buffer[payloadStart..<payloadEnd])
        readOffset = payloadEnd
        if readOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            readOffset = 0
        } else if readOffset >= 4096 {
            buffer.removeFirst(readOffset)
            readOffset = 0
        }
        return frame
    }

    /// Extracts all complete frames currently buffered.
    public mutating func extractFrames() throws -> [Data] {
        var frames: [Data] = []
        while let frame = try nextFrame() {
            frames.append(frame)
        }
        return frames
    }
}
