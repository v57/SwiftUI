import Foundation

#if os(Windows)
import WinSDK
#elseif os(Linux) || os(Android)
internal import SecretService
#endif

/// Device-bound keys, standing in for the Secure Enclave. A key's `dataRepresentation` is its private key sealed
/// to this device's user (DPAPI on Windows; on Linux and Android AES-GCM under a key kept in `SecretService`: the user's keyring,
/// or storage the Android Keystore encrypts): it
/// opens only on this machine, for this account, which is what code that stores a Secure Enclave key blob relies
/// on. Unlike the Secure Enclave the private key is in memory while the key is used.
public enum SecureEnclave {
    /// Whether keys can be sealed to the device (Windows: DPAPI; Linux, Android: a Secret Service answers).
    public static var isAvailable: Bool {
        #if os(Windows)
        true
        #elseif os(Linux) || os(Android)
        DeviceSeal.storedKey != nil
        #else
        false
        #endif
    }

    public enum Error: Swift.Error, Sendable {
        case unavailable
        case sealFailed
        case unsealFailed
    }

    public enum P256 {
        public enum Signing {
            public struct PrivateKey: @unchecked Sendable {
                let key: Crypto.P256.Signing.PrivateKey

                public init(compactRepresentable: Bool = true, accessControl: SecAccessControl = .default, authenticationContext: Any? = nil) throws {
                    guard SecureEnclave.isAvailable else { throw Error.unavailable }
                    key = Crypto.P256.Signing.PrivateKey(compactRepresentable: compactRepresentable)
                }

                public init(dataRepresentation: Data, authenticationContext: Any? = nil) throws {
                    key = try Crypto.P256.Signing.PrivateKey(rawRepresentation: DeviceSeal.open(dataRepresentation))
                }

                public var dataRepresentation: Data { (try? DeviceSeal.seal(key.rawRepresentation)) ?? Data() }
                #if os(Android)
                /// `dataRepresentation` for the developer's other apps on the device too, sealed under a key they share
                /// (`SharedStore`); any of them opens it.
                public var sharedDataRepresentation: Data { (try? DeviceSeal.seal(key.rawRepresentation, shared: true)) ?? Data() }
                /// Whether a key's representation is the shared one.
                public func isShared(_ dataRepresentation: Data) -> Bool { dataRepresentation.first == DeviceSeal.sharedKeyVersion }
                #endif
                public var publicKey: Crypto.P256.Signing.PublicKey { key.publicKey }

                public func signature<D: DataProtocol>(for data: D) throws -> Crypto.P256.Signing.ECDSASignature {
                    try key.signature(for: data)
                }

                public func signature<D: Digest>(for digest: D) throws -> Crypto.P256.Signing.ECDSASignature {
                    try key.signature(for: digest)
                }
            }
        }

        public enum KeyAgreement {
            public struct PrivateKey: @unchecked Sendable {
                let key: Crypto.P256.KeyAgreement.PrivateKey

                public init(compactRepresentable: Bool = true, accessControl: SecAccessControl = .default, authenticationContext: Any? = nil) throws {
                    guard SecureEnclave.isAvailable else { throw Error.unavailable }
                    key = Crypto.P256.KeyAgreement.PrivateKey(compactRepresentable: compactRepresentable)
                }

                public init(dataRepresentation: Data, authenticationContext: Any? = nil) throws {
                    key = try Crypto.P256.KeyAgreement.PrivateKey(rawRepresentation: DeviceSeal.open(dataRepresentation))
                }

                public var dataRepresentation: Data { (try? DeviceSeal.seal(key.rawRepresentation)) ?? Data() }
                public var publicKey: Crypto.P256.KeyAgreement.PublicKey { key.publicKey }

                public func sharedSecretFromKeyAgreement(with publicKeyShare: Crypto.P256.KeyAgreement.PublicKey) throws -> SharedSecret {
                    try key.sharedSecretFromKeyAgreement(with: publicKeyShare)
                }
            }
        }
    }
}

/// Access control for a device key (Apple's `SecAccessControl`). Keys here have no user-presence gating; the
/// value is accepted and ignored.
public struct SecAccessControl: Sendable {
    public static let `default` = SecAccessControl()
    public init() {}
}

/// Seals bytes to this device's user.
enum DeviceSeal {
    static func seal(_ data: Data, shared: Bool = false) throws -> Data {
        #if os(Windows)
        return try crypt(data, protect: true)
        #elseif os(Linux) || os(Android)
        guard let key = shared ? sharedKey : storedKey else { throw SecureEnclave.Error.unavailable }
        guard let sealed = try? AES.GCM.seal(data, using: key).combined else { throw SecureEnclave.Error.sealFailed }
        return Data([shared ? sharedKeyVersion : storedKeyVersion]) + sealed
        #else
        throw SecureEnclave.Error.unavailable
        #endif
    }

    static func open(_ data: Data) throws -> Data {
        #if os(Windows)
        return try crypt(data, protect: false)
        #elseif os(Linux) || os(Android)
        guard let version = data.first, let key = version == sharedKeyVersion ? sharedKey : storedKey else { throw SecureEnclave.Error.unavailable }
        guard version == storedKeyVersion || version == sharedKeyVersion, let box = try? AES.GCM.SealedBox(combined: data.dropFirst()),
              let opened = try? AES.GCM.open(box, using: key)
        else { throw SecureEnclave.Error.unsealFailed }
        return opened
        #else
        throw SecureEnclave.Error.unavailable
        #endif
    }

    #if os(Windows)
    private static func crypt(_ data: Data, protect: Bool) throws -> Data {
        var bytes = [UInt8](data)
        return try bytes.withUnsafeMutableBufferPointer { buffer -> Data in
            var input = DATA_BLOB(cbData: DWORD(buffer.count), pbData: buffer.baseAddress)
            var output = DATA_BLOB()
            let ok = protect
                ? CryptProtectData(&input, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), &output)
                : CryptUnprotectData(&input, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), &output)
            guard ok, let pointer = output.pbData else { throw protect ? SecureEnclave.Error.sealFailed : SecureEnclave.Error.unsealFailed }
            defer { LocalFree(pointer) }
            return Data(bytes: pointer, count: Int(output.cbData))
        }
    }
    #endif

    #if os(Linux) || os(Android)
    /// The first byte of a seal on Linux and Android: AES-GCM (nonce, ciphertext, tag) under `storedKey`.
    private static let storedKeyVersion: UInt8 = 1
    /// The same under `sharedKey` (Android).
    static let sharedKeyVersion: UInt8 = 2
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedKeys: [String: SymmetricKey] = [:]

    /// This user's sealing key: 256 random bits kept in the Secret Service's login collection, made on first use;
    /// nil when no Secret Service answers.
    static var storedKey: SymmetricKey? { key("key") }
    /// The one the developer's apps on an Android device share.
    static var sharedKey: SymmetricKey? { key("shared") }

    private static func key(_ account: String) -> SymmetricKey? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cachedKeys[account] { return cached }
        let service = "dev.v57.device-seal"
        do {
            if let stored = try SecretService.read(service: service, account: account), stored.count == 32 {
                cachedKeys[account] = SymmetricKey(data: stored)
            } else {
                let key = SymmetricKey(size: .bits256)
                let bytes = key.withUnsafeBytes { Data($0) }
                try SecretService.write(bytes, service: service, account: account, label: "v57 device key")
                cachedKeys[account] = key
            }
        } catch {
            return nil
        }
        return cachedKeys[account]
    }
    #endif
}
