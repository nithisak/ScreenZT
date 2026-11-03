// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import Foundation
import Security
import BigInt

/// Matches the legacy Carbit handshake: Base64 SPKI public key and an RSA *private*
/// PKCS#1-v1.5 operation on HUID. This is a protocol-specific operation, NOT a
/// conventional secure digital signature; do not use it for new authentication.
final class RSACompatibility {
    private let modulus: BigUInt
    private let privateExponent: BigUInt
    let publicKeyBase64: String

    init() throws {
        let params: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 1024,
            kSecAttrIsPermanent as String: false
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(params as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let privateBytes = SecKeyCopyExternalRepresentation(privateKey, &error) as Data?,
              let publicBytes = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw RSAError.keyCreation
        }
        let parts = try DERReader.parseRSAPrivate(privateBytes)
        modulus = BigUInt(bytes: parts.n)
        privateExponent = BigUInt(bytes: parts.d)
        // SecKeyCopyExternalRepresentation of RSA public key returns PKCS#1
        // RSAPublicKey, whereas Android KeyPair.public.encoded is X.509 SPKI.
        let algorithm = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7,
                              0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])
        let spki = DERReader.sequence(algorithm + DERReader.tagged(0x03, Data([0]) + publicBytes))
        publicKeyBase64 = spki.base64EncodedString()
    }

    func signHUID(_ text: String) throws -> String {
        let message = Array(text.utf8)
        let size = 128 // RSA 1024 bits, mirrors upstream Carbit SDK
        guard message.count <= size - 11 else { throw RSAError.messageTooLong }
        var padded: [UInt8] = [0, 1]
        padded.append(contentsOf: repeatElement(UInt8(0xff), count: size - 3 - message.count))
        padded.append(0)
        padded.append(contentsOf: message)
        let value = BigUInt(bytes: padded).power(privateExponent, modulus: modulus)
        return Data(value.beBytes(paddedTo: size)).base64EncodedString()
    }

    enum RSAError: Error { case keyCreation, invalidKey, messageTooLong }
}

private extension BigUInt {
    init(bytes: [UInt8]) {
        self = bytes.reduce(BigUInt(0)) { ($0 << 8) + BigUInt($1) }
    }
    func beBytes(paddedTo width: Int) -> [UInt8] {
        var number = self
        var bytes: [UInt8] = []
        while number > 0 {
            bytes.append(UInt8((number & BigUInt(255)).description) ?? 0)
            number >>= 8
        }
        bytes.reverse()
        return [UInt8](repeating: 0, count: Swift.max(0, width - bytes.count)) + bytes
    }
}

private struct DERReader {
    private let bytes: [UInt8]
    private var index = 0

    init(_ data: Data) { bytes = Array(data) }

    mutating func read(_ expected: UInt8) throws -> [UInt8] {
        guard index < bytes.count, bytes[index] == expected else { throw RSACompatibility.RSAError.invalidKey }
        index += 1
        guard index < bytes.count else { throw RSACompatibility.RSAError.invalidKey }
        var length = Int(bytes[index]); index += 1
        if length & 0x80 != 0 {
            let n = length & 0x7f
            guard n > 0, n <= 4, index + n <= bytes.count else { throw RSACompatibility.RSAError.invalidKey }
            length = 0
            for _ in 0..<n { length = length * 256 + Int(bytes[index]); index += 1 }
        }
        guard length >= 0, index + length <= bytes.count else { throw RSACompatibility.RSAError.invalidKey }
        let result = Array(bytes[index..<(index + length)])
        index += length
        return result
    }

    static func parseRSAPrivate(_ raw: Data) throws -> (n: [UInt8], d: [UInt8]) {
        var outer = DERReader(raw)
        let sequenceBody = try outer.read(0x30)
        var seq = DERReader(Data(sequenceBody))
        _ = try seq.read(0x02) // version
        let n = try seq.read(0x02) // modulus
        _ = try seq.read(0x02) // public exponent
        let d = try seq.read(0x02) // private exponent
        return (n, d)
    }

    private static func encodedLength(_ length: Int) -> Data {
        if length < 128 { return Data([UInt8(length)]) }
        var n = length, digits = [UInt8]()
        while n > 0 { digits.insert(UInt8(n & 0xff), at: 0); n >>= 8 }
        return Data([0x80 | UInt8(digits.count)] + digits)
    }
    static func tagged(_ tag: UInt8, _ data: Data) -> Data {
        Data([tag]) + encodedLength(data.count) + data
    }
    static func sequence(_ data: Data) -> Data { tagged(0x30, data) }
}
