import CommonCrypto
import CryptoKit
import Foundation
import Security

struct PrivateIdentity: Codable {
    let exchange: Data
    let signing: Data

    init() {
        exchange = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        signing = Curve25519.Signing.PrivateKey().rawRepresentation
    }

    func publicKeys() throws -> PublicIdentity {
        let exchangeKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: exchange)
        let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: signing)
        return PublicIdentity(
            exchange: exchangeKey.publicKey.rawRepresentation.base64EncodedString(),
            signing: signingKey.publicKey.rawRepresentation.base64EncodedString()
        )
    }
}

enum Privacy {
    private static func random(_ count: Int) throws -> Data {
        var bytes = Data(count: count)
        let result = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        guard result == errSecSuccess else { throw AppError("Secure randomness is unavailable.") }
        return bytes
    }

    static func bytes(_ base64: String) throws -> Data {
        guard let data = Data(base64Encoded: base64) else { throw AppError("Invalid encrypted data.") }
        return data
    }

    private static func derive(_ password: String, salt: Data) throws -> Data {
        let passwordBytes = Array(password.utf8)
        var output = [UInt8](repeating: 0, count: 32)
        let count = output.count
        let status = salt.withUnsafeBytes { saltBuffer in
            passwordBytes.withUnsafeBytes { passwordBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBuffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                    passwordBuffer.count,
                    saltBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    saltBuffer.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    600_000,
                    &output,
                    count
                )
            }
        }
        guard status == kCCSuccess else { throw AppError("Could not derive the encryption key.") }
        return Data(output)
    }

    static func auth(_ email: String, password: String) throws -> String {
        try derive(password, salt: Data("Rahman iOS v1 login:\(email)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func wrap(_ identity: PrivateIdentity, email: String, password: String) throws -> String {
        let salt = try random(32)
        let key = try SymmetricKey(data: derive(password, salt: Data("Rahman iOS v1 vault".utf8) + salt))
        let data = try JSONEncoder().encode(identity)
        let sealed = try AES.GCM.seal(data, using: key, authenticating: Data(email.utf8))
        guard let combined = sealed.combined else { throw AppError("Could not protect the device keys.") }
        return (salt + combined).base64EncodedString()
    }

    static func unwrap(_ vault: String, email: String, password: String) throws -> PrivateIdentity {
        let value = try bytes(vault)
        guard value.count > 60 else { throw AppError("Invalid key vault.") }
        let key = try SymmetricKey(data: derive(password, salt: Data("Rahman iOS v1 vault".utf8) + value.prefix(32)))
        let box = try AES.GCM.SealedBox(combined: value.dropFirst(32))
        let data = try AES.GCM.open(box, using: key, authenticating: Data(email.utf8))
        return try JSONDecoder().decode(PrivateIdentity.self, from: data)
    }

    static func fingerprint(_ key: PublicIdentity) -> String {
        SHA256.hash(data: Data("\(key.exchange):\(key.signing)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func proof(_ box: Envelope, label: String) -> Data {
        var fields = [label, box.ephemeral, box.iv, box.data]
        for id in box.keys.keys.sorted() {
            fields.append(id)
            fields.append(box.keys[id]!)
        }
        return fields.reduce(into: Data()) { output, value in
            let bytes = Data(value.utf8)
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { output.append(contentsOf: $0) }
            output.append(bytes)
        }
    }

    private static func wrappingKey(
        _ privateKey: Curve25519.KeyAgreement.PrivateKey,
        _ remote: String,
        context: Data,
        recipient: String
    ) throws -> SymmetricKey {
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes(remote))
        return try privateKey.sharedSecretFromKeyAgreement(with: key).hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("Rahman iOS v1 envelope".utf8),
            sharedInfo: context + Data(recipient.utf8),
            outputByteCount: 32
        )
    }

    static func seal<T: Encodable>(
        _ payload: T, for recipients: [Member], label: String, identity: PrivateIdentity
    ) throws -> Envelope {
        let context = Data(label.utf8)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let contentKey = SymmetricKey(size: .bits256)
        let rawKey = contentKey.withUnsafeBytes { Data($0) }
        let sealed = try AES.GCM.seal(JSONEncoder().encode(payload), using: contentKey, authenticating: context)
        var keys: [String: String] = [:]
        for recipient in recipients {
            guard let remote = recipient.key else { throw AppError("A member needs to activate their invitation first.") }
            let key = try wrappingKey(ephemeral, remote.exchange, context: context, recipient: recipient.id)
            guard let wrapped = try AES.GCM.seal(rawKey, using: key, authenticating: context).combined else {
                throw AppError("Could not protect a recipient key.")
            }
            keys[recipient.id] = wrapped.base64EncodedString()
        }
        let publicKey = ephemeral.publicKey.rawRepresentation.base64EncodedString()
        let iv = Data(sealed.nonce).base64EncodedString()
        let data = (sealed.ciphertext + sealed.tag).base64EncodedString()
        let unsigned = Envelope(ephemeral: publicKey, iv: iv, data: data, keys: keys, sig: "")
        let signer = try Curve25519.Signing.PrivateKey(rawRepresentation: identity.signing)
        let signature = try signer.signature(for: proof(unsigned, label: label)).base64EncodedString()
        return Envelope(ephemeral: publicKey, iv: iv, data: data, keys: keys, sig: signature)
    }

    static func open<T: Decodable>(
        _ box: Envelope, sender: Member, label: String, owner: String, identity: PrivateIdentity
    ) throws -> T {
        guard let signing = sender.key?.signing, let recipientKey = box.keys[owner] else {
            throw AppError("Missing encryption key.")
        }
        let verify = try Curve25519.Signing.PublicKey(rawRepresentation: bytes(signing))
        guard try verify.isValidSignature(bytes(box.sig), for: proof(box, label: label)) else {
            throw AppError("The sender’s signature could not be verified.")
        }
        let context = Data(label.utf8)
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: identity.exchange)
        let wrapping = try wrappingKey(privateKey, box.ephemeral, context: context, recipient: owner)
        let key = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes(recipientKey)), using: wrapping, authenticating: context)
        let data = try bytes(box.data)
        guard data.count >= 16 else { throw AppError("Invalid encrypted content.") }
        let sealed = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: bytes(box.iv)), ciphertext: data.dropLast(16), tag: data.suffix(16)
        )
        let clear = try AES.GCM.open(sealed, using: SymmetricKey(data: key), authenticating: context)
        return try JSONDecoder().decode(T.self, from: clear)
    }
}

enum DeviceVault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.rahman.rahmanchat",
         kSecAttrAccount as String: "active-session"]
    }

    static func save(_ session: StoredSession) throws {
        let data = try JSONEncoder().encode(session)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw AppError("Could not save the session in Keychain.") }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw AppError("Could not save the session in Keychain.")
        }
    }

    static func load() -> StoredSession? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(StoredSession.self, from: data)
    }

    static func clear() { SecItemDelete(query as CFDictionary) }
}
