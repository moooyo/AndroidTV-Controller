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

        let int64Values: [Int64] = [-1, -9_000_000_000, Int64.min, Int64.max, 0, 123_456_789_012]
        for value in int64Values {
            var encoder = ProtoEncoder()
            encoder.writeInt64(value, fieldNumber: 1, omitDefault: false)
            var decoder = ProtoDecoder(data: encoder.data)
            let tag = try #require(try decoder.readTag())
            #expect(tag.fieldNumber == 1)
            #expect(tag.wireType == .varint)
            #expect(try decoder.readInt64() == value)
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

        let batchPayload = RemoteImeBatchEdit(
            imeCounter: 7,
            fieldCounter: 3,
            editInfo: [
                RemoteEditInfo(
                    textFieldStatus: RemoteImeObject(start: 0, end: 2, value: "Hello 客厅电视")
                )
            ]
        )
        #expect(try RemoteImeBatchEdit(decoding: batchPayload.encode()) == batchPayload)
        // Verify RemoteEditInfo encodes ONLY field 2 (no bogus varint field 1).
        let editBytes = batchPayload.editInfo[0].encode()
        #expect(editBytes.first == 0x12) // (2 << 3) | 2
        // Verify Client -> Server outer field 21 tag = (21 << 3) | 2 = 0xAA 0x01.
        let imeBatchWire = RemoteMessage(remoteImeBatchEdit: batchPayload).encode()
        #expect(Array(imeBatchWire.prefix(2)) == [0xAA, 0x01])

        // Verify RemoteEditInfo editorAction (field 5) wire encoding and round-trip.
        let actionEdit = RemoteEditInfo(editorAction: RemoteImeAction(action: 3))
        #expect(actionEdit.encode().first == 0x2A) // (5 << 3) | 2
        #expect(try RemoteEditInfo(decoding: actionEdit.encode()) == actionEdit)

        let imeKey = RemoteMessage(
            remoteImeKeyInject: RemoteImeKeyInject(
                appInfo: RemoteAppInfo(
                    counter: 5,
                    inputType: 1,
                    imeOptions: 0x1000_0003,
                    actionId: 0,
                    hintText: "Search",
                    label: "YouTube",
                    appPackage: "com.google.android.youtube.tv"
                ),
                textFieldStatus: RemoteTextFieldStatus(counterField: 2, value: "search", start: 0, end: 6, label: "Search")
            )
        )
        #expect(try RemoteMessage(decoding: imeKey.encode()) == imeKey)

        // Server -> Client field 21: RemoteImeShowWindow (shown: true / false)
        let imeShowTrue = RemoteMessage(
            remoteImeShowWindow: RemoteImeShowWindow(shown: true, val2: 1)
        )
        #expect(try RemoteMessage(decoding: imeShowTrue.encode()) == imeShowTrue)

        let imeShowFalse = RemoteMessage(
            remoteImeShowWindow: RemoteImeShowWindow(shown: false, val2: 0)
        )
        let decodedShowFalse = try RemoteMessage(decoding: imeShowFalse.encode())
        #expect(decodedShowFalse.remoteImeShowWindow == RemoteImeShowWindow(shown: false, val2: 0))

        // Server -> Client field 22: RemoteImeTextFieldUpdate (field 1 bool, field 2 RemoteTextFieldStatus)
        let imeUpdate = RemoteMessage(
            remoteImeTextFieldUpdate: RemoteImeTextFieldUpdate(
                isFromThisClient: true,
                textFieldStatus: RemoteTextFieldStatus(counterField: 247, value: "哈哈", start: 2, end: 2, label: "Search")
            )
        )
        let imeUpdateWire = imeUpdate.encode()
        // Outer field 22 tag = (22 << 3) | 2 = 0xB2 0x01
        #expect(Array(imeUpdateWire.prefix(2)) == [0xB2, 0x01])
        #expect(try RemoteMessage(decoding: imeUpdateWire) == imeUpdate)

        // Server -> Client field 23: RemoteImeSelection
        let imeSel = RemoteMessage(
            remoteImeSelectionUpdate: RemoteImeSelection(start: 2, end: 2)
        )
        #expect(try RemoteMessage(decoding: imeSel.encode()) == imeSel)

        // Server -> Client field 29: RemoteImeCompletions (tag = (29 << 3) | 2 = 0xEA 0x01)
        let imeCompletions = RemoteMessage(
            remoteImeCompletions: RemoteImeCompletions(
                counter: 12,
                completions: [
                    RemoteImeCompletion(id: 101, position: 0, text: "arcane season 2", label: "Arcane Season 2"),
                    RemoteImeCompletion(id: 102, position: 1, text: "arcane soundtrack", label: "")
                ]
            )
        )
        let completionsWire = imeCompletions.encode()
        #expect(Array(completionsWire.prefix(2)) == [0xEA, 0x01])
        #expect(try RemoteMessage(decoding: completionsWire) == imeCompletions)

        let appLink = RemoteMessage(
            remoteAppLinkLaunchRequest: RemoteAppLinkLaunchRequest(appLink: "https://youtube.com")
        )
        #expect(try RemoteMessage(decoding: appLink.encode()) == appLink)

        let recursiveError = RemoteMessage(
            remoteError: RemoteError(value: true, message: keyInject)
        )
        #expect(try RemoteMessage(decoding: recursiveError.encode()) == recursiveError)
    }

    @Test("ATVRemoteClient advances fieldCounter and preserves imeText across TV field-22 updates")
    @MainActor
    func imeFieldCounterAndReplaceTextLifecycle() throws {
        let client = ATVRemoteClient()

        // 1. TV opens Plezy search box: Field 20 (RemoteImeKeyInject with IME_ACTION_SEARCH = 3) + Field 21 (shown=true)
        client.applyIncomingImeMessage(
            RemoteMessage(
                remoteImeKeyInject: RemoteImeKeyInject(
                    appInfo: RemoteAppInfo(
                        counter: 12,
                        imeOptions: 0x1000_0003, // FLAG_NO_EXTRACT_UI | IME_ACTION_SEARCH
                        label: "Plezy",
                        appPackage: "com.edde746.plezy"
                    ),
                    textFieldStatus: RemoteTextFieldStatus(counterField: 241, value: "")
                )
            )
        )
        client.applyIncomingImeMessage(
            RemoteMessage(remoteImeShowWindow: RemoteImeShowWindow(shown: true))
        )
        #expect(client.imeCounter == 12)
        #expect(client.fieldCounter == 241)
        #expect(client.resolvedEditorAction == 3)
        #expect(client.imeText == "")
        #expect(client.imeActive == true)
        #expect(client.imeShowGeneration == 1)

        // 2. First replacement replaces [0, 0] with "哈哈" using fieldCounter 241.
        let batch1 = client.makeReplaceTextBatch("哈哈")
        #expect(batch1.imeCounter == 12)
        #expect(batch1.fieldCounter == 241)
        #expect(batch1.editInfo == [RemoteEditInfo(textFieldStatus: RemoteImeObject(start: 0, end: 0, value: "哈哈"))])

        // 3. TV echoes Field 22 (raw wire decode) advancing fieldCounter 241 -> 247 with value "哈哈".
        let rawField22 = RemoteMessage(
            remoteImeTextFieldUpdate: RemoteImeTextFieldUpdate(
                isFromThisClient: true,
                textFieldStatus: RemoteTextFieldStatus(counterField: 247, value: "哈哈", start: 2, end: 2)
            )
        ).encode()
        let decodedField22 = try RemoteMessage(decoding: rawField22)
        client.applyIncomingImeMessage(decodedField22)

        #expect(client.fieldCounter == 247)
        #expect(client.imeText == "哈哈")
        #expect(client.imeActive == true)
        #expect(client.imeShowGeneration == 1) // Text echoes must not re-trigger keyboard show generation.

        // 4. Atomic submit packs replacement [0, 2] + editorAction(3) into one batch with no Enter key fallback.
        let (submitBatch, needsEnterFallback) = client.makeSubmitTextBatch("哈利波特")
        #expect(needsEnterFallback == false)
        #expect(submitBatch.fieldCounter == 247)
        #expect(
            submitBatch.editInfo == [
                RemoteEditInfo(textFieldStatus: RemoteImeObject(start: 0, end: 2, value: "哈利波特")),
                RemoteEditInfo(editorAction: RemoteImeAction(action: 3))
            ]
        )

        // 5. Custom EditorInfo.actionId takes precedence over imeOptions; unspecified imeOptions requests Enter fallback.
        client.applyIncomingImeMessage(
            RemoteMessage(
                remoteImeKeyInject: RemoteImeKeyInject(
                    appInfo: RemoteAppInfo(counter: 12, imeOptions: 6, actionId: 42),
                    textFieldStatus: RemoteTextFieldStatus(counterField: 248, value: "")
                )
            )
        )
        #expect(client.resolvedEditorAction == 42)
        let (customSubmit, customFallback) = client.makeSubmitTextBatch("test")
        #expect(customFallback == false)
        #expect(customSubmit.editInfo.last == RemoteEditInfo(editorAction: RemoteImeAction(action: 42)))

        client.applyIncomingImeMessage(
            RemoteMessage(
                remoteImeKeyInject: RemoteImeKeyInject(
                    appInfo: RemoteAppInfo(counter: 12, imeOptions: 0, actionId: 0),
                    textFieldStatus: RemoteTextFieldStatus(counterField: 249, value: "哈哈")
                )
            )
        )
        #expect(client.resolvedEditorAction == nil)
        let (unspecifiedSubmit, unspecifiedFallback) = client.makeSubmitTextBatch("哈哈")
        #expect(unspecifiedFallback == true)
        #expect(unspecifiedSubmit.editInfo.count == 1)

        // 6. TV hides IME window on same field: imeActive becomes false, imeText/fieldCounter stay intact.
        client.applyIncomingImeMessage(
            RemoteMessage(remoteImeShowWindow: RemoteImeShowWindow(shown: false))
        )
        #expect(client.imeActive == false)
        #expect(client.fieldCounter == 249)
        #expect(client.imeText == "哈哈")

        // 7. TV moves focus out of editable input (Field 20 with nil textFieldStatus): resets field state.
        client.applyIncomingImeMessage(
            RemoteMessage(
                remoteImeKeyInject: RemoteImeKeyInject(
                    appInfo: RemoteAppInfo(counter: 13, label: "Plezy", appPackage: "com.edde746.plezy"),
                    textFieldStatus: nil
                )
            )
        )
        #expect(client.imeCounter == 13)
        #expect(client.fieldCounter == 0)
        #expect(client.imeText == "")
        #expect(client.resolvedEditorAction == nil)
    }

    @Test("ATVRemoteClient tracks IME completions per counter and clears on hide or focus change")
    @MainActor
    func imeCompletionsLifecycle() {
        let client = ATVRemoteClient()

        client.applyIncomingImeMessage(
            RemoteMessage(
                remoteImeKeyInject: RemoteImeKeyInject(
                    appInfo: RemoteAppInfo(counter: 20, inputType: 0x01, imeOptions: 3, hintText: "Search YouTube"),
                    textFieldStatus: RemoteTextFieldStatus(counterField: 1, value: "arc")
                )
            )
        )
        client.applyIncomingImeMessage(
            RemoteMessage(remoteImeShowWindow: RemoteImeShowWindow(shown: true))
        )
        #expect(client.imeHintText == "Search YouTube")
        #expect(client.imeFieldTraits.returnKeyKind == .search)

        // Matching counter populates completions and filters blank items.
        client.applyIncomingImeMessage(
            RemoteMessage(
                remoteImeCompletions: RemoteImeCompletions(
                    counter: 20,
                    completions: [
                        RemoteImeCompletion(id: 1, position: 0, text: "arcane", label: "Arcane"),
                        RemoteImeCompletion(id: 2, position: 1, text: "", label: ""),
                        RemoteImeCompletion(id: 3, position: 2, text: "arcade", label: "")
                    ]
                )
            )
        )
        #expect(client.imeCompletions.count == 2)
        #expect(client.imeCompletions[0].displayText == "Arcane")
        #expect(client.imeCompletions[0].commitText == "arcane")
        #expect(client.imeCompletions[1].displayText == "arcade")

        // Stale counter is ignored.
        client.applyIncomingImeMessage(
            RemoteMessage(
                remoteImeCompletions: RemoteImeCompletions(
                    counter: 19,
                    completions: [RemoteImeCompletion(id: 9, position: 0, text: "stale", label: "Stale")]
                )
            )
        )
        #expect(client.imeCompletions.count == 2)
        #expect(client.imeCompletions[0].commitText == "arcane")

        // Hiding IME window clears completions.
        client.applyIncomingImeMessage(
            RemoteMessage(remoteImeShowWindow: RemoteImeShowWindow(shown: false))
        )
        #expect(client.imeCompletions.isEmpty)
    }

    @Test("ATVRemoteClient receive staleness checks threshold boundaries accurately")
    @MainActor
    func receiveStalenessEvaluation() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        // Infinite threshold never marks an active connection stale (brief .inactive overlays).
        #expect(ATVRemoteClient.isReceiveStale(lastReceivedAt: .distantPast, now: base, thresholdSeconds: .infinity) == false)

        // Zero or negative threshold forces reconnect immediately.
        #expect(ATVRemoteClient.isReceiveStale(lastReceivedAt: base, now: base, thresholdSeconds: 0) == true)

        // Within watchdog window -> healthy; past threshold -> stale.
        let recent = base.addingTimeInterval(-10)
        let expired = base.addingTimeInterval(-17)
        #expect(ATVRemoteClient.isReceiveStale(lastReceivedAt: recent, now: base, thresholdSeconds: 16) == false)
        #expect(ATVRemoteClient.isReceiveStale(lastReceivedAt: expired, now: base, thresholdSeconds: 16) == true)
        #expect(ATVRemoteClient.isReceiveStale(lastReceivedAt: .distantPast, now: base, thresholdSeconds: 16) == true)
    }

    @Test("RemoteImeFieldTraits maps Android InputType and EditorInfo imeOptions accurately")
    func imeFieldTraitsMapping() {
        // Password text field with DONE action
        let password = RemoteImeFieldTraits(inputType: 0x0000_0081, imeOptions: 0x1000_0006, hintText: "  Wi-Fi Password  ")
        #expect(password.isSecure == true)
        #expect(password.keyboardKind == .default)
        #expect(password.returnKeyKind == .done)
        #expect(password.disableAutocorrection == true)
        #expect(password.autocapitalization == .none)
        #expect(password.hintText == "Wi-Fi Password")

        // Numeric PIN password
        let pin = RemoteImeFieldTraits(inputType: 0x0000_0012, imeOptions: 2, hintText: "PIN")
        #expect(pin.isSecure == true)
        #expect(pin.keyboardKind == .numberPad)
        #expect(pin.returnKeyKind == .go)

        // Decimal vs signed number
        #expect(RemoteImeFieldTraits(inputType: 0x0000_2002, imeOptions: 0, hintText: "").keyboardKind == .decimalPad)
        #expect(RemoteImeFieldTraits(inputType: 0x0000_1002, imeOptions: 0, hintText: "").keyboardKind == .numbersAndPunctuation)
        #expect(RemoteImeFieldTraits(inputType: 0x0000_0003, imeOptions: 5, hintText: "").keyboardKind == .phonePad)
        #expect(RemoteImeFieldTraits(inputType: 0x0000_0003, imeOptions: 5, hintText: "").returnKeyKind == .next)

        // URI & Email
        let uri = RemoteImeFieldTraits(inputType: 0x0000_0011, imeOptions: 2, hintText: "Server URL")
        #expect(uri.keyboardKind == .url)
        #expect(uri.disableAutocorrection == true)
        #expect(uri.returnKeyKind == .go)

        let email = RemoteImeFieldTraits(inputType: 0x0000_0021, imeOptions: 5, hintText: "Email")
        #expect(email.keyboardKind == .emailAddress)
        #expect(email.disableAutocorrection == true)

        // Search box with sentence capitalization
        let search = RemoteImeFieldTraits(inputType: 0x0000_4001, imeOptions: 3, hintText: "Search movies")
        #expect(search.keyboardKind == .default)
        #expect(search.autocapitalization == .sentences)
        #expect(search.returnKeyKind == .search)
        #expect(search.isSecure == false)
    }

    @Test("TVAppLinkExtractor extracts and normalizes YouTube, Bilibili, Live, and custom scheme links")
    func tvAppLinkExtraction() {
        // YouTube youtu.be with timestamp + tracking si=
        let ytShort = TVAppLinkExtractor.extract(from: "Check this out https://youtu.be/dQw4w9WgXcQ?si=abc123&t=42")
        #expect(ytShort?.kind == .youtube)
        #expect(ytShort?.urlString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42")

        // YouTube Shorts -> canonical /watch?v=
        let ytShorts = TVAppLinkExtractor.extract(from: "https://youtube.com/shorts/abcDEF12345?feature=share")
        #expect(ytShorts?.kind == .youtube)
        #expect(ytShorts?.urlString == "https://www.youtube.com/watch?v=abcDEF12345")

        // YouTube Live -> canonical /watch?v=
        let ytLive = TVAppLinkExtractor.extract(from: "https://m.youtube.com/live/liveID99999")
        #expect(ytLive?.kind == .youtube)
        #expect(ytLive?.urlString == "https://www.youtube.com/watch?v=liveID99999")

        // Bilibili share text with CJK punctuation
        let biliShare = TVAppLinkExtractor.extract(from: "【4K HDR 演示片】 https://b23.tv/AbCdEfG。")
        #expect(biliShare?.kind == .bilibili)
        #expect(biliShare?.targetApp == .bv)
        #expect(biliShare?.isRecognizedTVMediaLink == true)
        #expect(biliShare?.urlString == "https://b23.tv/AbCdEfG")

        // Bilibili non-video article falls back to generic web (never auto-cast)
        let biliArticle = TVAppLinkExtractor.extract(from: "https://www.bilibili.com/read/cv123456")
        #expect(biliArticle?.kind == .web)
        #expect(biliArticle?.isRecognizedTVMediaLink == false)

        // YouTube non-video page falls back to generic web (never auto-cast)
        let ytAbout = TVAppLinkExtractor.extract(from: "https://www.youtube.com/about/")
        #expect(ytAbout?.kind == .web)
        #expect(ytAbout?.isRecognizedTVMediaLink == false)

        // Live streaming URLs
        let biliLive = TVAppLinkExtractor.extract(from: "https://live.bilibili.com/21452505")
        #expect(biliLive?.kind == .bilibiliLive)
        #expect(biliLive?.targetApp == .pureLive)
        #expect(TVAppLinkExtractor.extract(from: "https://www.huya.com/660000")?.kind == .huya)
        #expect(TVAppLinkExtractor.extract(from: "https://www.douyu.com/9999")?.kind == .douyu)
        #expect(TVAppLinkExtractor.extract(from: "https://live.douyin.com/123456")?.kind == .douyin)
        #expect(TVAppLinkExtractor.extract(from: "https://live.kuaishou.com/u/streamer123")?.kind == .kuaishou)
        #expect(TVAppLinkExtractor.extract(from: "https://cc.163.com/361433")?.kind == .cc)

        // Custom TV deep-link schemes
        #expect(TVAppLinkExtractor.extract(from: "plezy://media/12345")?.kind == .plezy)
        #expect(TVAppLinkExtractor.extract(from: "purelive://room/huya/660000")?.kind == .pureLive)

        // Ordinary web page is extracted for manual casting but not recognized for auto-cast
        let genericWeb = TVAppLinkExtractor.extract(from: "https://example.com/article")
        #expect(genericWeb?.kind == .web)
        #expect(genericWeb?.isRecognizedTVMediaLink == false)

        // Non-URL text returns nil
        #expect(TVAppLinkExtractor.extract(from: "just some random text without links") == nil)
        #expect(TVAppLinkExtractor.extract(from: "   ") == nil)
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
