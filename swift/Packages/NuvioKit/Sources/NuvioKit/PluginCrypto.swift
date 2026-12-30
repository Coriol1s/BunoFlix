import CryptoSwift
import Foundation

/// The hashing and AES calls plugins make. Bytes cross as hex.
enum PluginCrypto {
    enum Failure: Error { case unsupported, badInput }

    static func bytes(_ hex: String) throws -> [UInt8] {
        let digits = Array(hex.utf8)
        guard digits.count.isMultiple(of: 2) else { throw Failure.badInput }
        func value(_ c: UInt8) throws -> UInt8 {
            switch c {
            case 48...57: c - 48
            case 97...102: c - 87
            case 65...70: c - 55
            default: throw Failure.badInput
            }
        }
        return try stride(from: 0, to: digits.count, by: 2).map { try value(digits[$0]) << 4 | value(digits[$0 + 1]) }
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    private static func name(_ algorithm: String) -> String { algorithm.uppercased().filter { $0.isLetter || $0.isNumber } }

    static func digest(_ algorithm: String, _ data: [UInt8]) throws -> [UInt8] {
        switch name(algorithm) {
        case "MD5": Digest.md5(data)
        case "SHA1": Digest.sha1(data)
        case "SHA256": Digest.sha256(data)
        case "SHA384": Digest.sha384(data)
        case "SHA512": Digest.sha512(data)
        default: throw Failure.unsupported
        }
    }

    private static func variant(_ algorithm: String) throws -> HMAC.Variant {
        switch name(algorithm) {
        case "MD5": .md5
        case "SHA1": .sha1
        case "SHA256": .sha2(.sha256)
        case "SHA384": .sha2(.sha384)
        case "SHA512": .sha2(.sha512)
        default: throw Failure.unsupported
        }
    }

    static func hmac(_ algorithm: String, key: [UInt8], _ data: [UInt8]) throws -> [UInt8] {
        try HMAC(key: key, variant: variant(algorithm)).authenticate(data)
    }

    static func pbkdf2(password: [UInt8], salt: [UInt8], iterations: Int, bits: Int, _ algorithm: String) throws -> [UInt8] {
        guard iterations > 0, iterations <= 200_000, bits > 0, bits <= 4096, bits.isMultiple(of: 8) else { throw Failure.badInput }
        return try PKCS5.PBKDF2(password: password, salt: salt, iterations: iterations, keyLength: bits / 8,
                                variant: variant(algorithm)).calculate()
    }

    static func aes(_ mode: String, key: [UInt8], iv: [UInt8], _ data: [UInt8], encrypt: Bool) throws -> [UInt8] {
        let mode = mode.uppercased()
        let padding: Padding = mode.contains("NOPADDING") ? .noPadding : .pkcs7
        if mode.contains("GCM") {
            // the tag travels at the end of the ciphertext, as in WebCrypto.
            let gcm = GCM(iv: iv, mode: .combined)
            let cipher = try AES(key: key, blockMode: gcm, padding: .noPadding)
            return encrypt ? try cipher.encrypt(data) : try cipher.decrypt(data)
        }
        let cipher = if mode.contains("ECB") { try AES(key: key, blockMode: ECB(), padding: padding) }
            else if mode.contains("CTR") { try AES(key: key, blockMode: CTR(iv: iv), padding: .noPadding) }
            else { try AES(key: key, blockMode: CBC(iv: iv), padding: padding) }
        return encrypt ? try cipher.encrypt(data) : try cipher.decrypt(data)
    }
}
