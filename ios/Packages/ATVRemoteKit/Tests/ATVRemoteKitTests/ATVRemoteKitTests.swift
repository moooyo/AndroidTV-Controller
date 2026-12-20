import CryptoKit
import Foundation
import Security
import Testing
@testable import ATVRemoteKit

@Suite("ProtoWire & Framing")
struct ProtoWireTests {
    @Test("Varint round-trip covers boundary and negative int32 values")
    func varintRoundTrip() throws {
        let uintValues: [UInt64] = [0, 1, 127, 128, 129, 16_383, 16_384, 622, UInt64(UInt32.max), UInt64.max]
        for value in uintValues {
            var encoder = ProtoEncoder()
            encoder.writeVarint(value)
            var decoder = ProtoDecoder(data: encoder.data)
            #expect(try decoder.readVarint() == value)
            #expect(decoder.isAtEnd)
        }

        let int32Values: [Int32] = [-1, -42, Int32.min, Int32.max, 200, 402]
        for value in int32Values {
            var encoder = ProtoEncoder()
            encoder.writeInt32(value, fieldNumber: 1, omitDefault: false)
            var decoder = ProtoDecoder(data: encoder.data)
            let tag = try #require(try decoder.readTag())
            #expect(tag.fieldNumber == 1)
            #expect(tag.wireType == .varint)
            #expect(try decoder.readInt32() == value)
        }
    }

    @Test("Unknown fields of all wire types are skipped cleanly")
    func unknownFieldSkipping() throws {
        var encoder = ProtoEncoder()
        // Field 99: fixed32
        encoder.writeTag(fieldNumber: 99, wireType: .fixed32)
        var raw = encoder.data
        raw.append(contentsOf: [0x01, 0x02, 0x03, 0x04])
        // Field 100: fixed64
        var enc2 = ProtoEncoder()
        enc2.writeTag(fieldNumber: 100, wireType: .fixed64)
        raw.append(enc2.data)
        raw.append(contentsOf: [0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80])
        // Field 1: known string
        var enc3 = ProtoEncoder()
        enc3.writeString("TX5", fieldNumber: 1)
        raw.append(enc3.data)

        let ack = try PairingRequestAck(decoding: raw)
        #expect(ack.serverName == "TX5")
    }

    @Test("FrameAccumulator deframes split byte-by-byte TCP chunks including multi-byte varint headers")
    func fragmentedFraming() throws {
        let smallPayload = Data([0x08, 0x02, 0x10, 0xC8, 0x01])
        let largePayload = Data(repeating: 0xAB, count: 300) // Requires 2-byte varint length (0xAC 0x02)
        let emptyPayload = Data()

        var stream = Data()
        stream.append(ProtoFraming.encodeFrame(smallPayload))
        stream.append(ProtoFraming.encodeFrame(largePayload))
        stream.append(ProtoFraming.encodeFrame(emptyPayload))

        var accumulator = FrameAccumulator()
        var extracted: [Data] = []

        for byte in stream {
            accumulator.append(Data([byte]))
            extracted.append(contentsOf: try accumulator.extractFrames())
        }

        #expect(extracted.count == 3)
        #expect(extracted[0] == smallPayload)
        #expect(extracted[1] == largePayload)
        #expect(extracted[2] == emptyPayload)
        #expect(accumulator.bufferedByteCount == 0)
    }

    @Test("FrameAccumulator rejects frames exceeding maxFrameSize")
    func oversizedFrameRejected() {
        var enc = ProtoEncoder()
        enc.writeVarint(2_000_000)
        var accumulator = FrameAccumulator(maxFrameSize: 1024)
        accumulator.append(enc.data)
        #expect(throws: ProtoWireError.frameTooLarge(2_000_000)) {
            _ = try accumulator.nextFrame()
        }
    }
}

@Suite("ATV Protocol Messages")
struct ATVProtocolMessageTests {
    @Test("PairingMessage exact wire encoding and round-trip for every pairing step")
    func pairingMessagesRoundTrip() throws {
        let req = PairingMessage(
            protocolVersion: 2,
            status: .ok,
            pairingRequest: PairingRequest(serviceName: "com.test", clientName: "iPhone")
        )
        let reqBytes = req.encode()
        // Field 1 (protocol_version = 2): 0x08 0x02
        // Field 2 (status = 200): 0x10 0xC8 0x01
        #expect(Array(reqBytes.prefix(5)) == [0x08, 0x02, 0x10, 0xC8, 0x01])
        #expect(try PairingMessage(decoding: reqBytes) == req)

        let option = PairingMessage(
            protocolVersion: 2,
            status: .ok,
            pairingOption: PairingOption(
                inputEncodings: [PairingEncoding(type: .hexadecimal, symbolLength: 6)],
                outputEncodings: [PairingEncoding(type: .numeric, symbolLength: 4)],
                preferredRole: .input
            )
        )
        #expect(try PairingMessage(decoding: option.encode()) == option)

        let config = PairingMessage(
            protocolVersion: 2,
            status: .ok,
            pairingConfiguration: PairingConfiguration(
                encoding: PairingEncoding(type: .hexadecimal, symbolLength: 6),
                clientRole: .input
            )
        )
        #expect(try PairingMessage(decoding: config.encode()) == config)

        // Empty submessage presence must survive wire round-trip.
        let configAck = PairingMessage(
            protocolVersion: 2,
            status: .ok,
            pairingConfigurationAck: PairingConfigurationAck()
        )
        let decodedConfigAck = try PairingMessage(decoding: configAck.encode())
        #expect(decodedConfigAck.pairingConfigurationAck != nil)
        #expect(decodedConfigAck == configAck)

        let secret = PairingMessage(
            protocolVersion: 2,
            status: .ok,
            pairingSecret: PairingSecret(secret: Data(0..<32))
        )
        #expect(try PairingMessage(decoding: secret.encode()) == secret)

        let badSecret = PairingMessage(protocolVersion: 2, status: .badSecret)
        #expect(try PairingMessage(decoding: badSecret.encode()) == badSecret)
    }

    @Test("RemoteMessage exact wire encoding and round-trip")
    func remoteMessagesRoundTrip() throws {
        let configure = RemoteMessage(
            remoteConfigure: RemoteConfigure(
                code1: 622,
                deviceInfo: RemoteDeviceInfo(
                    model: "iPhone16,1",
                    vendor: "Apple",
                    unknown1: 1,
                    unknown2: "1",
                    packageName: "dev.moooyo.androidtvcontroller",
                    appVersion: "1.0.0"
                )
            )
        )
        #expect(try RemoteMessage(decoding: configure.encode()) == configure)

        let setActive = RemoteMessage(remoteSetActive: RemoteSetActive(active: 622))
        #expect(try RemoteMessage(decoding: setActive.encode()) == setActive)

        let pingReq = RemoteMessage(remotePingRequest: RemotePingRequest(val1: 42))
        #expect(try RemoteMessage(decoding: pingReq.encode()) == pingReq)

        let pingResp = RemoteMessage(remotePingResponse: RemotePingResponse(val1: 42))
        #expect(try RemoteMessage(decoding: pingResp.encode()) == pingResp)

        // Exact wire bytes for RemoteKeyInject(KEYCODE_DPAD_CENTER = 23, SHORT = 3)
        // Outer field 10 (length-delimited): tag = (10<<3)|2 = 0x52, len = 4
        // Inner: field 1 = 23 (0x08 0x17), field 2 = 3 (0x10 0x03)
        let keyInject = RemoteMessage(
            remoteKeyInject: RemoteKeyInject(keyCode: .dpadCenter, direction: .short)
        )
        #expect(Array(keyInject.encode()) == [0x52, 0x04, 0x08, 0x17, 0x10, 0x03])
        #expect(try RemoteMessage(decoding: keyInject.encode()) == keyInject)

        // RemoteStart(started: false) must preserve submessage presence
        let startFalse = RemoteMessage(remoteStart: RemoteStart(started: false))
        let decodedStartFalse = try RemoteMessage(decoding: startFalse.encode())
        #expect(decodedStartFalse.remoteStart == RemoteStart(started: false))

        let startTrue = RemoteMessage(remoteStart: RemoteStart(started: true))
        #expect(try RemoteMessage(decoding: startTrue.encode()) == startTrue)

        let volume = RemoteMessage(
            remoteSetVolumeLevel: RemoteSetVolumeLevel(
                unknown1: 1,
                unknown2: 2,
                playerModel: "TX5",
                unknown4: 0,
                unknown5: 0,
                volumeMax: 25,
                volumeLevel: 14,
                volumeMuted: true
            )
        )
        #expect(try RemoteMessage(decoding: volume.encode()) == volume)

        let imeBatch = RemoteMessage(
            remoteImeBatchEdit: RemoteImeBatchEdit(
                imeCounter: 7,
                fieldCounter: 3,
                editInfo: [
                    RemoteEditInfo(
                        insert: 1,
                        textFieldStatus: RemoteImeObject(start: 0, end: 0, value: "Hello 客厅电视")
                    )
                ]
            )
        )
        #expect(try RemoteMessage(decoding: imeBatch.encode()) == imeBatch)

        let imeKey = RemoteMessage(
            remoteImeKeyInject: RemoteImeKeyInject(
                appInfo: RemoteAppInfo(counter: 5, label: "YouTube", appPackage: "com.google.android.youtube.tv"),
                textFieldStatus: RemoteTextFieldStatus(counterField: 2, value: "search", start: 0, end: 6, label: "Search")
            )
        )
        #expect(try RemoteMessage(decoding: imeKey.encode()) == imeKey)

        let imeShow = RemoteMessage(
            remoteImeShowRequest: RemoteImeShowRequest(
                remoteTextFieldStatus: RemoteTextFieldStatus(counterField: 9, value: "", label: "Query")
            )
        )
        #expect(try RemoteMessage(decoding: imeShow.encode()) == imeShow)

        let appLink = RemoteMessage(
            remoteAppLinkLaunchRequest: RemoteAppLinkLaunchRequest(appLink: "https://youtube.com")
        )
        #expect(try RemoteMessage(decoding: appLink.encode()) == appLink)

        let recursiveError = RemoteMessage(
            remoteError: RemoteError(value: true, message: keyInject)
        )
        #expect(try RemoteMessage(decoding: recursiveError.encode()) == recursiveError)
    }
}

@Suite("ClientIdentity, X.509 DER & Pairing Secret")
struct ClientIdentityTests {
    @Test("Pure-Swift X.509 v3 self-signed certificate parses in Security.framework and verifies signature")
    func x509GenerationAndRSAExtraction() throws {
        let identity = try ClientIdentity.ephemeral(commonName: "Orchard-Remote-Test")

        // Verify Security.framework parses subject summary.
        let summary = SecCertificateCopySubjectSummary(identity.certificate) as String?
        #expect(summary == "Orchard-Remote-Test")

        // Verify RSA public key extraction from SecKey and from X.509 DER SubjectPublicKeyInfo match identically.
        let fromPublicKey = try RSAPublicKey.extract(fromPublicKey: identity.publicKey)
        let fromCertificate = try RSAPublicKey.extract(fromCertificate: identity.certificate)
        #expect(fromPublicKey == fromCertificate)
        #expect(fromCertificate == identity.rsaPublicKey)

        // 2048-bit RSA modulus must be 256 bytes with no leading 0x00 byte; standard exponent 65537 = 01 00 01.
        #expect(fromCertificate.modulus.count == 256)
        #expect(fromCertificate.modulus.first != 0x00)
        #expect(fromCertificate.exponent == Data([0x01, 0x00, 0x01]))

        // Verify self-signature on TBSCertificate using SecCertificateCopyKey.
        let certPublicKey = try #require(SecCertificateCopyKey(identity.certificate))
        var certReader = ASN1Reader(data: identity.certificateDER)
        let certSeq = try certReader.readElement(expectedTag: 0x30)
        var bodyReader = ASN1Reader(data: certSeq.content)
        let tbsStart = certSeq.content
        let tbsElem = try bodyReader.readElement(expectedTag: 0x30)
        _ = try bodyReader.readElement(expectedTag: 0x30) // signatureAlgorithm
        let sigBitString = try bodyReader.readElement(expectedTag: 0x03)
        let signature = Data(sigBitString.content.dropFirst()) // strip unused-bits byte

        // Reconstruct raw TBSCertificate DER (tag + length + content) from prefix of certSeq.content.
        let tbsTotalLen = certSeq.content.count - (certSeq.content.count - (tbsElem.content.count + 4))
        // Easier: encode tag 0x30 + length + tbsElem.content via ASN1Writer.
        let tbsRaw = ASN1Writer.tlv(tag: 0x30, content: tbsElem.content)
        #expect(tbsStart.starts(with: tbsRaw))
        _ = tbsTotalLen

        var verifyError: Unmanaged<CFError>?
        let verified = SecKeyVerifySignature(
            certPublicKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            tbsRaw as CFData,
            signature as CFData,
            &verifyError
        )
        #expect(verified)

        // Verify DER export/import round-trip.
        let privDER = try identity.exportPrivateKeyDER()
        let restored = try ClientIdentity.fromDER(privateKeyDER: privDER, certificateDER: identity.certificateDER)
        #expect(restored.rsaPublicKey == identity.rsaPublicKey)
    }

    @Test("SHA-256 pairing secret computation validates matching PIN and rejects mismatch immediately")
    func pairingSecretCalculationAndMismatch() throws {
        let client = try ClientIdentity.ephemeral(commonName: "Client")
        let server = try ClientIdentity.ephemeral(commonName: "TX5-Server")

        let nonce: [UInt8] = [0x4A, 0x9F]

        // Independently compute expected alpha per Android TV Remote v2 spec.
        var hasher = SHA256()
        hasher.update(data: client.rsaPublicKey.modulus)
        hasher.update(data: client.rsaPublicKey.exponent)
        hasher.update(data: server.rsaPublicKey.modulus)
        hasher.update(data: server.rsaPublicKey.exponent)
        hasher.update(data: Data(nonce))
        let expectedAlpha = Data(hasher.finalize())

        let validPinUpper = String(format: "%02X%02X%02X", expectedAlpha[0], nonce[0], nonce[1])
        let validPinLowerWithSpaces = "  \(validPinUpper.lowercased())\n"

        let computed1 = try PairingSecretCalculator.computeSecret(
            clientKey: client.rsaPublicKey,
            serverKey: server.rsaPublicKey,
            hexPin: validPinUpper
        )
        let computed2 = try PairingSecretCalculator.computeSecret(
            clientKey: client.rsaPublicKey,
            serverKey: server.rsaPublicKey,
            hexPin: validPinLowerWithSpaces
        )
        #expect(computed1 == expectedAlpha)
        #expect(computed2 == expectedAlpha)

        // Flip checksum byte -> must throw PairingError.invalidPin immediately.
        let wrongCheckByte = expectedAlpha[0] ^ 0xFF
        let mismatchedPin = String(format: "%02X%02X%02X", wrongCheckByte, nonce[0], nonce[1])
        #expect(throws: PairingError.invalidPin) {
            _ = try PairingSecretCalculator.computeSecret(
                clientKey: client.rsaPublicKey,
                serverKey: server.rsaPublicKey,
                hexPin: mismatchedPin
            )
        }

        // Malformed PINs must throw PairingError.malformedPin.
        for bad in ["", "12345", "1234567", "ZZZZZZ"] {
            #expect(throws: PairingError.malformedPin) {
                _ = try PairingSecretCalculator.computeSecret(
                    clientKey: client.rsaPublicKey,
                    serverKey: server.rsaPublicKey,
                    hexPin: bad
                )
            }
        }
    }
}
