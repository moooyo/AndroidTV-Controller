import CryptoKit
import Foundation
import Security

// MARK: - Errors

public enum ClientIdentityError: Error, Sendable, Equatable, LocalizedError {
    case keyGenerationFailed(Int32)
    case keyExportFailed(Int32)
    case keyImportFailed(Int32)
    case signingFailed(Int32)
    case certificateCreationFailed
    case invalidASN1(String)
    case invalidRSAPublicKey(String)
    case keychainError(Int32)
    case missingSecIdentity

    public var errorDescription: String? {
        switch self {
        case .keyGenerationFailed(let status):
            return "RSA key generation failed (OSStatus \(status))."
        case .keyExportFailed(let status):
            return "RSA key export failed (OSStatus \(status))."
        case .keyImportFailed(let status):
            return "RSA key import failed (OSStatus \(status))."
        case .signingFailed(let status):
            return "X.509 certificate signing failed (OSStatus \(status))."
        case .certificateCreationFailed:
            return "Security.framework rejected generated X.509 DER certificate."
        case .invalidASN1(let detail):
            return "Invalid ASN.1 DER structure: \(detail)"
        case .invalidRSAPublicKey(let detail):
            return "Invalid RSA public key: \(detail)"
        case .keychainError(let status):
            return "Keychain operation failed (OSStatus \(status))."
        case .missingSecIdentity:
            return "ClientIdentity has no SecIdentity bound for TLS (use loadOrCreate for Keychain-backed TLS)."
        }
    }
}

public enum PairingError: Error, Sendable, Equatable, LocalizedError {
    case invalidPin
    case malformedPin
    case missingServerCertificate
    case connectionFailed(String)
    case connectionTimedOut
    case unexpectedMessage(String)
    case serverRejected(PairingMessage.Status)
    case invalidState(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidPin:
            return String(localized: "The 6-character pairing PIN does not match.", bundle: .module)
        case .malformedPin:
            return String(localized: "Pairing PIN must be exactly 6 hexadecimal characters.", bundle: .module)
        case .missingServerCertificate:
            return String(localized: "Peer TV certificate was not captured during TLS handshake.", bundle: .module)
        case .connectionFailed(let reason):
            return String(localized: "Pairing connection failed: \(reason)", bundle: .module)
        case .connectionTimedOut:
            return String(localized: "Timed out connecting to TV pairing port.", bundle: .module)
        case .unexpectedMessage(let detail):
            return String(localized: "Unexpected pairing message: \(detail)", bundle: .module)
        case .serverRejected(let status):
            return String(localized: "TV rejected pairing step with status \(status.rawValue).", bundle: .module)
        case .invalidState(let detail):
            return String(localized: "Invalid pairing state: \(detail)", bundle: .module)
        case .cancelled:
            return String(localized: "Pairing session was cancelled.", bundle: .module)
        }
    }
}

// MARK: - RSA Public Key Components

/// Unsigned big-endian RSA public key components (with leading 0x00 bytes stripped)
/// as required by Android TV Remote Protocol v2 pairing secret hashing.
public struct RSAPublicKey: Sendable, Equatable {
    public let modulus: Data
    public let exponent: Data

    public init(modulus: Data, exponent: Data) {
        self.modulus = Self.stripLeadingZeroBytes(modulus)
        self.exponent = Self.stripLeadingZeroBytes(exponent)
    }

    public static func extract(fromPublicKey publicKey: SecKey) throws -> RSAPublicKey {
        var cfError: Unmanaged<CFError>?
        guard let externalRep = SecKeyCopyExternalRepresentation(publicKey, &cfError) as Data? else {
            let code = (cfError?.takeRetainedValue() as Error? as NSError?)?.code ?? Int(errSecInternalError)
            throw ClientIdentityError.keyExportFailed(Int32(code))
        }
        return try extractFromPKCS1(externalRep)
    }

    public static func extract(fromCertificate certificate: SecCertificate) throws -> RSAPublicKey {
        let certDER = SecCertificateCopyData(certificate) as Data
        return try extractFromX509CertificateDER(certDER)
    }

    /// Parses PKCS#1 `RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }`.
    public static func extractFromPKCS1(_ der: Data) throws -> RSAPublicKey {
        var outer = ASN1Reader(data: der)
        let seq = try outer.readElement(expectedTag: 0x30)
        var inner = ASN1Reader(data: seq.content)
        let modulusElem = try inner.readElement(expectedTag: 0x02)
        let exponentElem = try inner.readElement(expectedTag: 0x02)
        let modulus = stripLeadingZeroBytes(modulusElem.content)
        let exponent = stripLeadingZeroBytes(exponentElem.content)
        guard !modulus.isEmpty, !exponent.isEmpty else {
            throw ClientIdentityError.invalidRSAPublicKey("Empty modulus or exponent.")
        }
        return RSAPublicKey(modulus: modulus, exponent: exponent)
    }

    /// Parses an X.509 DER certificate's SubjectPublicKeyInfo to extract the RSA modulus and exponent.
    public static func extractFromX509CertificateDER(_ certDER: Data) throws -> RSAPublicKey {
        var certReader = ASN1Reader(data: certDER)
        let certSeq = try certReader.readElement(expectedTag: 0x30)

        var certBodyReader = ASN1Reader(data: certSeq.content)
        let tbsSeq = try certBodyReader.readElement(expectedTag: 0x30)

        var tbsReader = ASN1Reader(data: tbsSeq.content)
        let first = try tbsReader.readElement()
        if first.tag == 0xA0 {
            // Explicit [0] version present (v2/v3); next element is serialNumber.
            _ = try tbsReader.readElement(expectedTag: 0x02)
        } else if first.tag != 0x02 {
            throw ClientIdentityError.invalidASN1("Expected version [0] or serialNumber INTEGER in TBSCertificate.")
        }

        // Skip signature, issuer, validity, subject.
        _ = try tbsReader.readElement(expectedTag: 0x30) // signature
        _ = try tbsReader.readElement(expectedTag: 0x30) // issuer
        _ = try tbsReader.readElement(expectedTag: 0x30) // validity
        _ = try tbsReader.readElement(expectedTag: 0x30) // subject

        // Read SubjectPublicKeyInfo ::= SEQUENCE { algorithm AlgorithmIdentifier, subjectPublicKey BIT STRING }
        let spkiSeq = try tbsReader.readElement(expectedTag: 0x30)
        var spkiReader = ASN1Reader(data: spkiSeq.content)
        _ = try spkiReader.readElement(expectedTag: 0x30) // algorithm
        let bitString = try spkiReader.readElement(expectedTag: 0x03)

        guard bitString.content.count > 1 else {
            throw ClientIdentityError.invalidRSAPublicKey("SubjectPublicKey BIT STRING is too short.")
        }
        let unusedBits = bitString.content[bitString.content.startIndex]
        guard unusedBits == 0 else {
            throw ClientIdentityError.invalidRSAPublicKey("Unexpected non-zero unused bits (\(unusedBits)) in BIT STRING.")
        }
        let pkcs1Bytes = Data(bitString.content.dropFirst())
        return try extractFromPKCS1(pkcs1Bytes)
    }

    static func stripLeadingZeroBytes(_ data: Data) -> Data {
        var idx = data.startIndex
        while idx < data.endIndex && data[idx] == 0x00 {
            idx = data.index(after: idx)
        }
        if idx == data.endIndex {
            return data.isEmpty ? Data() : Data([0x00])
        }
        return Data(data[idx..<data.endIndex])
    }
}

// MARK: - Pairing Secret Calculator

public enum PairingSecretCalculator {
    /// Parses a 6-character hex PIN into 3 bytes.
    public static func parseHexPin(_ hexPin: String) throws -> [UInt8] {
        let cleaned = hexPin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count == 6 else {
            throw PairingError.malformedPin
        }
        let chars = Array(cleaned.utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(3)
        for i in stride(from: 0, to: 6, by: 2) {
            guard let hi = hexValue(chars[i]), let lo = hexValue(chars[i + 1]) else {
                throw PairingError.malformedPin
            }
            bytes.append((hi << 4) | lo)
        }
        return bytes
    }

    /// Computes Android TV Remote Protocol v2 pairing secret `alpha` and validates `alpha[0] == codeBytes[0]`.
    public static func computeSecret(
        clientKey: RSAPublicKey,
        serverKey: RSAPublicKey,
        hexPin: String
    ) throws -> Data {
        let codeBytes = try parseHexPin(hexPin)
        var hasher = SHA256()
        hasher.update(data: clientKey.modulus)
        hasher.update(data: clientKey.exponent)
        hasher.update(data: serverKey.modulus)
        hasher.update(data: serverKey.exponent)
        hasher.update(data: Data(codeBytes[1...2]))
        let digest = Data(hasher.finalize())

        guard digest[0] == codeBytes[0] else {
            throw PairingError.invalidPin
        }
        return digest
    }

    private static func hexValue(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            return ascii - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"):
            return ascii - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"):
            return ascii - UInt8(ascii: "A") + 10
        default:
            return nil
        }
    }
}

// MARK: - ClientIdentity

/// Manages the RSA-2048 client keypair and self-signed X.509 v3 certificate used for TLS client auth
/// on Android TV Remote Protocol v2 (ports 6467 and 6466).
public final class ClientIdentity: @unchecked Sendable {
    public let privateKey: SecKey
    public let publicKey: SecKey
    public let certificate: SecCertificate
    public let certificateDER: Data
    public let rsaPublicKey: RSAPublicKey
    public let secIdentity: SecIdentity?

    public init(
        privateKey: SecKey,
        publicKey: SecKey,
        certificate: SecCertificate,
        certificateDER: Data,
        rsaPublicKey: RSAPublicKey,
        secIdentity: SecIdentity? = nil
    ) {
        self.privateKey = privateKey
        self.publicKey = publicKey
        self.certificate = certificate
        self.certificateDER = certificateDER
        self.rsaPublicKey = rsaPublicKey
        self.secIdentity = secIdentity
    }

    /// Creates a fresh in-memory RSA-2048 identity + self-signed X.509 v3 certificate without touching Keychain.
    /// Ideal for unit tests on macOS and dry-run cryptographic verification.
    public static func ephemeral(
        commonName: String = "AndroidTV-Controller",
        validityYears: Int = 10
    ) throws -> ClientIdentity {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecAttrIsPermanent as String: false
        ]

        var cfError: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &cfError) else {
            let code = (cfError?.takeRetainedValue() as Error? as NSError?)?.code ?? Int(errSecInternalError)
            throw ClientIdentityError.keyGenerationFailed(Int32(code))
        }

        return try buildIdentity(
            privateKey: privateKey,
            commonName: commonName,
            validityYears: validityYears,
            secIdentity: nil
        )
    }

    /// Restores an in-memory `ClientIdentity` from raw PKCS#1 private key DER and X.509 certificate DER.
    public static func fromDER(privateKeyDER: Data, certificateDER: Data) throws -> ClientIdentity {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 2048
        ]
        var cfError: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateWithData(privateKeyDER as CFData, attributes as CFDictionary, &cfError) else {
            let code = (cfError?.takeRetainedValue() as Error? as NSError?)?.code ?? Int(errSecParam)
            throw ClientIdentityError.keyImportFailed(Int32(code))
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw ClientIdentityError.keyExportFailed(errSecInternalError)
        }
        guard let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
            throw ClientIdentityError.certificateCreationFailed
        }
        let rsaKey = try RSAPublicKey.extract(fromCertificate: certificate)
        return ClientIdentity(
            privateKey: privateKey,
            publicKey: publicKey,
            certificate: certificate,
            certificateDER: certificateDER,
            rsaPublicKey: rsaKey,
            secIdentity: nil
        )
    }

    /// Loads an existing Keychain-backed `ClientIdentity` or generates and persists a new RSA-2048 identity.
    public static func loadOrCreate(
        tag: String = "dev.moooyo.androidtvcontroller.client-identity",
        commonName: String = "AndroidTV-Controller",
        accessGroup: String? = nil,
        validityYears: Int = 10
    ) throws -> ClientIdentity {
        if let existing = try loadFromKeychain(tag: tag, accessGroup: accessGroup) {
            return existing
        }

        let created = try ephemeral(commonName: commonName, validityYears: validityYears)
        let secIdentity = try persistToKeychain(
            privateKey: created.privateKey,
            certificate: created.certificate,
            certificateDER: created.certificateDER,
            tag: tag,
            accessGroup: accessGroup
        )
        return ClientIdentity(
            privateKey: created.privateKey,
            publicKey: created.publicKey,
            certificate: created.certificate,
            certificateDER: created.certificateDER,
            rsaPublicKey: created.rsaPublicKey,
            secIdentity: secIdentity
        )
    }

    /// Deletes the persisted key and certificate for `tag` from Keychain.
    public static func deleteFromKeychain(
        tag: String = "dev.moooyo.androidtvcontroller.client-identity",
        accessGroup: String? = nil
    ) {
        let tagData = Data(tag.utf8)

        var keyQuery: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tagData
        ]
        var certQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: tag
        ]
        if let accessGroup {
            keyQuery[kSecAttrAccessGroup as String] = accessGroup
            certQuery[kSecAttrAccessGroup as String] = accessGroup
        }

        SecItemDelete(certQuery as CFDictionary)
        SecItemDelete(keyQuery as CFDictionary)
    }

    /// Exports the RSA private key in PKCS#1 DER format.
    public func exportPrivateKeyDER() throws -> Data {
        var cfError: Unmanaged<CFError>?
        guard let der = SecKeyCopyExternalRepresentation(privateKey, &cfError) as Data? else {
            let code = (cfError?.takeRetainedValue() as Error? as NSError?)?.code ?? Int(errSecInternalError)
            throw ClientIdentityError.keyExportFailed(Int32(code))
        }
        return der
    }

    /// Returns a `sec_identity_t` ready for `sec_protocol_options_set_local_identity`.
    public func makeTLSIdentity() throws -> sec_identity_t {
        guard let secIdentity, let wrapped = sec_identity_create(secIdentity) else {
            throw ClientIdentityError.missingSecIdentity
        }
        return wrapped
    }

    // MARK: - Internal Helpers

    private static func buildIdentity(
        privateKey: SecKey,
        commonName: String,
        validityYears: Int,
        secIdentity: SecIdentity?
    ) throws -> ClientIdentity {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw ClientIdentityError.keyExportFailed(errSecInternalError)
        }

        var cfError: Unmanaged<CFError>?
        guard let publicKeyPKCS1 = SecKeyCopyExternalRepresentation(publicKey, &cfError) as Data? else {
            let code = (cfError?.takeRetainedValue() as Error? as NSError?)?.code ?? Int(errSecInternalError)
            throw ClientIdentityError.keyExportFailed(Int32(code))
        }

        let certDER = try X509CertificateBuilder.buildSelfSignedCertificate(
            privateKey: privateKey,
            publicKeyPKCS1DER: publicKeyPKCS1,
            commonName: commonName,
            validityYears: validityYears
        )

        guard let certificate = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw ClientIdentityError.certificateCreationFailed
        }

        let rsaKey = try RSAPublicKey.extractFromPKCS1(publicKeyPKCS1)
        return ClientIdentity(
            privateKey: privateKey,
            publicKey: publicKey,
            certificate: certificate,
            certificateDER: certDER,
            rsaPublicKey: rsaKey,
            secIdentity: secIdentity
        )
    }

    private static func loadFromKeychain(tag: String, accessGroup: String?) throws -> ClientIdentity? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: tag,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let rawItem = item else {
            throw ClientIdentityError.keychainError(status)
        }
        guard CFGetTypeID(rawItem) == SecIdentityGetTypeID() else {
            throw ClientIdentityError.keychainError(errSecInternalError)
        }
        let secIdentity = rawItem as! SecIdentity

        var certRef: SecCertificate?
        let certStatus = SecIdentityCopyCertificate(secIdentity, &certRef)
        guard certStatus == errSecSuccess, let certificate = certRef else {
            throw ClientIdentityError.keychainError(certStatus)
        }

        var keyRef: SecKey?
        let keyStatus = SecIdentityCopyPrivateKey(secIdentity, &keyRef)
        guard keyStatus == errSecSuccess, let privateKey = keyRef else {
            throw ClientIdentityError.keychainError(keyStatus)
        }

        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw ClientIdentityError.keyExportFailed(errSecInternalError)
        }

        let certDER = SecCertificateCopyData(certificate) as Data
        let rsaKey = try RSAPublicKey.extract(fromCertificate: certificate)
        return ClientIdentity(
            privateKey: privateKey,
            publicKey: publicKey,
            certificate: certificate,
            certificateDER: certDER,
            rsaPublicKey: rsaKey,
            secIdentity: secIdentity
        )
    }

    private static func persistToKeychain(
        privateKey: SecKey,
        certificate: SecCertificate,
        certificateDER: Data,
        tag: String,
        accessGroup: String?
    ) throws -> SecIdentity {
        deleteFromKeychain(tag: tag, accessGroup: accessGroup)

        let tagData = Data(tag.utf8)

        var keyAdd: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: privateKey,
            kSecAttrApplicationTag as String: tagData,
            kSecAttrLabel as String: tag,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        var certAdd: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: tag,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        if let accessGroup {
            keyAdd[kSecAttrAccessGroup as String] = accessGroup
            certAdd[kSecAttrAccessGroup as String] = accessGroup
        }

        let keyStatus = SecItemAdd(keyAdd as CFDictionary, nil)
        guard keyStatus == errSecSuccess || keyStatus == errSecDuplicateItem else {
            throw ClientIdentityError.keychainError(keyStatus)
        }

        let certStatus = SecItemAdd(certAdd as CFDictionary, nil)
        guard certStatus == errSecSuccess || certStatus == errSecDuplicateItem else {
            throw ClientIdentityError.keychainError(certStatus)
        }

        var identityQuery: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        if let accessGroup {
            identityQuery[kSecAttrAccessGroup as String] = accessGroup
        }

        var result: CFTypeRef?
        let queryStatus = SecItemCopyMatching(identityQuery as CFDictionary, &result)
        guard queryStatus == errSecSuccess, let identities = result as? [SecIdentity] else {
            throw ClientIdentityError.keychainError(queryStatus)
        }

        for candidate in identities {
            var certRef: SecCertificate?
            if SecIdentityCopyCertificate(candidate, &certRef) == errSecSuccess,
               let candidateCert = certRef,
               (SecCertificateCopyData(candidateCert) as Data) == certificateDER {
                return candidate
            }
        }

        throw ClientIdentityError.missingSecIdentity
    }
}

// MARK: - X.509 v3 Self-Signed Certificate Builder

enum X509CertificateBuilder {
    static func buildSelfSignedCertificate(
        privateKey: SecKey,
        publicKeyPKCS1DER: Data,
        commonName: String,
        validityYears: Int
    ) throws -> Data {
        let now = Date()
        let notBefore = now.addingTimeInterval(-300) // 5 minutes clock-skew grace
        let notAfter = Calendar(identifier: .gregorian)
            .date(byAdding: .year, value: max(1, validityYears), to: now)
            ?? now.addingTimeInterval(TimeInterval(365 * 24 * 3600 * max(1, validityYears)))

        // Positive 16-byte random serial number (clear MSB so ASN.1 INTEGER is positive).
        var serialBytes = [UInt8](repeating: 0, count: 16)
        for i in serialBytes.indices {
            serialBytes[i] = UInt8.random(in: 0...255)
        }
        serialBytes[0] &= 0x7F
        if serialBytes[0] == 0 { serialBytes[0] = 0x01 }

        let sha256WithRSA = ASN1Writer.sequence([
            ASN1Writer.oid([1, 2, 840, 113549, 1, 1, 11]),
            ASN1Writer.null()
        ])

        let rsaEncryption = ASN1Writer.sequence([
            ASN1Writer.oid([1, 2, 840, 113549, 1, 1, 1]),
            ASN1Writer.null()
        ])

        let name = ASN1Writer.sequence([
            ASN1Writer.set([
                ASN1Writer.sequence([
                    ASN1Writer.oid([2, 5, 4, 3]), // commonName
                    ASN1Writer.utf8String(commonName)
                ])
            ])
        ])

        let validity = ASN1Writer.sequence([
            ASN1Writer.x509Time(notBefore),
            ASN1Writer.x509Time(notAfter)
        ])

        let subjectPublicKeyInfo = ASN1Writer.sequence([
            rsaEncryption,
            ASN1Writer.bitString(publicKeyPKCS1DER, unusedBits: 0)
        ])

        // Extensions: BasicConstraints (cA=FALSE), KeyUsage (digitalSignature | keyEncipherment), ExtKeyUsage (clientAuth)
        let basicConstraintsExt = ASN1Writer.sequence([
            ASN1Writer.oid([2, 5, 29, 19]),
            ASN1Writer.boolean(true),
            ASN1Writer.octetString(ASN1Writer.sequence([]))
        ])

        let keyUsageExt = ASN1Writer.sequence([
            ASN1Writer.oid([2, 5, 29, 15]),
            ASN1Writer.boolean(true),
            ASN1Writer.octetString(ASN1Writer.bitString(Data([0xA0]), unusedBits: 5))
        ])

        let extKeyUsageExt = ASN1Writer.sequence([
            ASN1Writer.oid([2, 5, 29, 37]),
            ASN1Writer.octetString(ASN1Writer.sequence([
                ASN1Writer.oid([1, 3, 6, 1, 5, 5, 7, 3, 2]) // id-kp-clientAuth
            ]))
        ])

        let extensions = ASN1Writer.explicitContext(
            tagNumber: 3,
            content: ASN1Writer.sequence([
                basicConstraintsExt,
                keyUsageExt,
                extKeyUsageExt
            ])
        )

        let tbsCertificate = ASN1Writer.sequence([
            ASN1Writer.explicitContext(tagNumber: 0, content: ASN1Writer.integer(Data([0x02]))), // v3
            ASN1Writer.integer(Data(serialBytes)),
            sha256WithRSA,
            name, // issuer
            validity,
            name, // subject
            subjectPublicKeyInfo,
            extensions
        ])

        var cfError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            tbsCertificate as CFData,
            &cfError
        ) as Data? else {
            let code = (cfError?.takeRetainedValue() as Error? as NSError?)?.code ?? Int(errSecInternalError)
            throw ClientIdentityError.signingFailed(Int32(code))
        }

        return ASN1Writer.sequence([
            tbsCertificate,
            sha256WithRSA,
            ASN1Writer.bitString(signature, unusedBits: 0)
        ])
    }
}

// MARK: - Minimal ASN.1 DER Reader & Writer

enum ASN1Writer {
    static func tlv(tag: UInt8, content: Data) -> Data {
        var result = Data(capacity: content.count + 5)
        result.append(tag)
        appendLength(content.count, to: &result)
        result.append(content)
        return result
    }

    static func sequence(_ elements: [Data]) -> Data {
        var body = Data()
        for elem in elements { body.append(elem) }
        return tlv(tag: 0x30, content: body)
    }

    static func set(_ elements: [Data]) -> Data {
        var body = Data()
        for elem in elements { body.append(elem) }
        return tlv(tag: 0x31, content: body)
    }

    static func explicitContext(tagNumber: UInt8, content: Data) -> Data {
        tlv(tag: 0xA0 | tagNumber, content: content)
    }

    static func integer(_ unsignedBigEndian: Data) -> Data {
        var bytes = RSAPublicKey.stripLeadingZeroBytes(unsignedBigEndian)
        if bytes.isEmpty {
            bytes = Data([0x00])
        } else if (bytes[bytes.startIndex] & 0x80) != 0 {
            bytes.insert(0x00, at: bytes.startIndex)
        }
        return tlv(tag: 0x02, content: bytes)
    }

    static func bitString(_ bytes: Data, unusedBits: UInt8 = 0) -> Data {
        var content = Data(capacity: bytes.count + 1)
        content.append(unusedBits)
        content.append(bytes)
        return tlv(tag: 0x03, content: content)
    }

    static func octetString(_ bytes: Data) -> Data {
        tlv(tag: 0x04, content: bytes)
    }

    static func null() -> Data {
        Data([0x05, 0x00])
    }

    static func boolean(_ value: Bool) -> Data {
        Data([0x01, 0x01, value ? 0xFF : 0x00])
    }

    static func utf8String(_ value: String) -> Data {
        tlv(tag: 0x0C, content: Data(value.utf8))
    }

    static func oid(_ components: [UInt32]) -> Data {
        precondition(components.count >= 2)
        var body = Data()
        body.append(UInt8(components[0] * 40 + components[1]))
        for component in components.dropFirst(2) {
            var remaining = component
            var encoded: [UInt8] = [UInt8(remaining & 0x7F)]
            remaining >>= 7
            while remaining > 0 {
                encoded.append(UInt8((remaining & 0x7F) | 0x80))
                remaining >>= 7
            }
            body.append(contentsOf: encoded.reversed())
        }
        return tlv(tag: 0x06, content: body)
    }

    static func x509Time(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0

        if (1950...2049).contains(year) {
            let formatted = String(
                format: "%02d%02d%02d%02d%02d%02dZ",
                year % 100, month, day, hour, minute, second
            )
            return tlv(tag: 0x17, content: Data(formatted.utf8))
        } else {
            let formatted = String(
                format: "%04d%02d%02d%02d%02d%02dZ",
                year, month, day, hour, minute, second
            )
            return tlv(tag: 0x18, content: Data(formatted.utf8))
        }
    }

    private static func appendLength(_ length: Int, to data: inout Data) {
        if length < 0x80 {
            data.append(UInt8(length))
        } else {
            var value = length
            var bytes: [UInt8] = []
            while value > 0 {
                bytes.append(UInt8(value & 0xFF))
                value >>= 8
            }
            bytes.reverse()
            data.append(0x80 | UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
    }
}

struct ASN1Element {
    let tag: UInt8
    let content: Data
}

struct ASN1Reader {
    private let bytes: [UInt8]
    private var offset: Int = 0

    init(data: Data) {
        self.bytes = Array(data)
    }

    mutating func readElement(expectedTag: UInt8? = nil) throws -> ASN1Element {
        guard offset < bytes.count else {
            throw ClientIdentityError.invalidASN1("Unexpected EOF reading tag.")
        }
        let tag = bytes[offset]
        offset += 1
        if let expectedTag, tag != expectedTag {
            throw ClientIdentityError.invalidASN1(
                String(format: "Expected tag 0x%02X, got 0x%02X.", expectedTag, tag)
            )
        }

        guard offset < bytes.count else {
            throw ClientIdentityError.invalidASN1("Unexpected EOF reading length.")
        }
        let firstLenByte = bytes[offset]
        offset += 1

        let length: Int
        if (firstLenByte & 0x80) == 0 {
            length = Int(firstLenByte)
        } else {
            let count = Int(firstLenByte & 0x7F)
            guard count > 0, count <= 4, offset + count <= bytes.count else {
                throw ClientIdentityError.invalidASN1("Invalid or unsupported DER length encoding.")
            }
            var decoded = 0
            for _ in 0..<count {
                decoded = (decoded << 8) | Int(bytes[offset])
                offset += 1
            }
            length = decoded
        }

        guard offset + length <= bytes.count else {
            throw ClientIdentityError.invalidASN1("DER element length exceeds buffer bounds.")
        }

        let content = Data(bytes[offset..<(offset + length)])
        offset += length
        return ASN1Element(tag: tag, content: content)
    }
}
