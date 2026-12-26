import CryptoKit
import Foundation

// MARK: - Party pairing
//
// Two devices that have never met agree on keys (Curve25519) and on a six-digit code both
// show. Somebody in between would hold different keys with each side, so the codes differ
// and the athletes see it. The host commits to its key before it sees the guest's, which
// leaves an attacker one guess in a million rather than time to search for a matching code.

nonisolated enum PartyPairing {
    /// What one side brings: its public key and a random value, fresh for every party.
    struct Hello: Equatable, Sendable {
        static let bytes = 64
        let key: Data
        let nonce: Data

        var data: Data { key + nonce }

        init(key: Data, nonce: Data) { (self.key, self.nonce) = (key, nonce) }

        init?(_ data: Data) {
            guard data.count == Self.bytes else { return nil }
            (key, nonce) = (Data(data.prefix(32)), Data(data.suffix(32)))
        }

        var commitment: Data { Data(SHA256.hash(data: Data("TriGenius party commitment".utf8) + data)) }
    }

    struct Identity: Sendable {
        let secret = Curve25519.KeyAgreement.PrivateKey()
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var hello: Hello { Hello(key: secret.publicKey.rawRepresentation, nonce: nonce) }
    }

    struct Keys: Sendable {
        /// Six digits.
        let code: String
        let host: SymmetricKey
        let guest: SymmetricKey
    }

    /// Both sides get the same keys and code from the same two hellos; nil for a key that is none.
    static func keys(_ mine: Identity, host: Hello, guest: Hello) -> Keys? {
        let isHost = mine.hello == host
        guard isHost || mine.hello == guest,
              let other = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: isHost ? guest.key : host.key),
              let shared = try? mine.secret.sharedSecretFromKeyAgreement(with: other) else { return nil }
        let transcript = Data(SHA256.hash(data: Data("TriGenius party 1".utf8) + host.data + guest.data))
        func key(_ use: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data(use.utf8), outputByteCount: 32)
        }
        let number = key("code").withUnsafeBytes { $0.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } } % 1_000_000
        return Keys(code: String(format: "%06llu", number), host: key("host"), guest: key("guest"))
    }
}

/// One direction of the connection, encrypted. Every message has its own number, so a
/// repeated, dropped or reordered one doesn't open.
nonisolated struct PartyCipher: Sendable {
    static let overhead = 16
    private let key: SymmetricKey
    private var count: UInt64 = 0

    init(key: SymmetricKey) { self.key = key }

    private mutating func nextNonce() throws -> ChaChaPoly.Nonce {
        defer { count += 1 }
        return try ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: count.bigEndian) { Data($0) })
    }

    mutating func seal(_ message: Data) throws -> Data {
        let box = try ChaChaPoly.seal(message, using: key, nonce: nextNonce())
        return box.ciphertext + box.tag
    }

    mutating func open(_ data: Data) throws -> Data {
        guard data.count >= Self.overhead else { throw CryptoKitError.incorrectParameterSize }
        let box = try ChaChaPoly.SealedBox(nonce: nextNonce(), ciphertext: data.dropLast(Self.overhead), tag: data.suffix(Self.overhead))
        return try ChaChaPoly.open(box, using: key)
    }
}

/// What the two devices tell each other once the connection is encrypted.
nonisolated enum PartyMessage: Equatable, Sendable {
    /// The athlete confirmed the code.
    case confirmed
    /// A `PartySummary`, sent only once both have confirmed.
    case summary(Data)
    case page(Int)
    /// A finger is held down: nothing moves on.
    case held(Bool)
    case leaving
    /// Says that the other side is still there.
    case alive

    /// Room for a summary and its kind.
    static let maxBytes = PartySummary.maxBytes + 1

    var data: Data {
        switch self {
        case .confirmed: Data([1])
        case .summary(let summary): Data([2]) + summary
        case .page(let index): Data([3, UInt8(clamping: index)])
        case .held(let isHeld): Data([4, isHeld ? 1 : 0])
        case .leaving: Data([5])
        case .alive: Data([6])
        }
    }

    init?(_ data: Data) {
        guard data.count <= Self.maxBytes, let kind = data.first else { return nil }
        let body = data.dropFirst()
        switch (kind, body.count) {
        case (1, 0): self = .confirmed
        case (2, 1...): self = .summary(Data(body))
        case (3, 1): self = .page(Int(body.first ?? 0))
        case (4, 1): self = .held(body.first == 1)
        case (5, 0): self = .leaving
        case (6, 0): self = .alive
        default: return nil
        }
    }
}
