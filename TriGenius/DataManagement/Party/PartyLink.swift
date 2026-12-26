#if os(iOS)
import Foundation
import Network

// MARK: - Party link
//
// The connection between two devices: found over Bonjour, straight from one to the other
// (Wi-Fi or Apple's peer-to-peer Wi-Fi), no server. Knows nothing of what is sent.

/// A party open nearby, as its host advertises it. Everything in it is a stranger's word.
struct PartyOffer: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let version: Int
    let year: Int
    /// The days of the year the host's summary covers.
    let days: Int
    let endpoint: NWEndpoint

    fileprivate init?(_ endpoint: Bonjour.Endpoint) {
        let record = endpoint.txtRecord
        guard let name = PartySummary.cleanName(endpoint.name), let version = record["v"].flatMap({ Int($0) }),
              let year = record["y"].flatMap({ Int($0) }), (1970...2200).contains(year),
              let days = record["d"].flatMap({ Int($0) }), (1...366).contains(days) else { return nil }
        (id, self.name, self.version, self.year, self.days) = (endpoint.id, name, version, year, days)
        self.endpoint = endpoint.nwEndpoint
    }
}

enum PartyLink {
    enum Failure: Error { case notAllowed, unreachable, timeout, broken }

    /// Also in the Info.plist's `NSBonjourServices`.
    private static let service = "_trigenius-party._tcp"

    private static var parameters: NWParametersBuilder<TCP> { .parameters { TCP() }.peerToPeerIncluded(true) }

    /// Advertises `summary`'s name, year and days until cancelled; `serve` runs for every
    /// device that connects.
    static func host(_ summary: PartySummary, onProblem: @escaping @MainActor (Failure) -> Void,
                     serve: @escaping @MainActor (NetworkConnection<TCP>) async -> Void) async throws {
        let record = NWTXTRecord(["v": String(PartySummary.version), "y": String(summary.year), "d": String(summary.days)])
        try await NetworkListener(for: .bonjour(name: summary.name, type: service, txtRecord: record), using: parameters)
            .onStateUpdate { @MainActor _, state in
                switch state {
                case .waiting(let error), .failed(let error): onProblem(failure(error))
                default: break
                }
            }
            .run { @MainActor connection in await serve(connection) }
    }

    /// Reports the parties nearby until cancelled.
    static func browse(onProblem: @escaping @MainActor (Failure) -> Void,
                       onChange: @escaping @MainActor ([PartyOffer]) -> Void) async throws {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        try await NetworkBrowser(for: .bonjour(service, includeTxtRecord: true), using: parameters)
            .onStateUpdate { @MainActor _, state in
                switch state {
                case .waiting(let error), .failed(let error): onProblem(failure(error))
                default: break
                }
            }
            .run { @MainActor endpoints in onChange(endpoints.compactMap(PartyOffer.init).sorted { $0.name < $1.name }) }
    }

    static func join(_ offer: PartyOffer, serve: @MainActor (NetworkConnection<TCP>) async -> Void) async throws {
        try await withNetworkConnection(to: offer.endpoint, using: parameters) { connection in await serve(connection) }
    }

    private static func failure(_ error: NWError) -> Failure {
        if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) { return .notAllowed }
        return .unreachable
    }
}

/// One connection: first the exchange of keys, then encrypted messages, each behind its
/// length.
struct PartyChannel {
    let connection: NetworkConnection<TCP>
    let isHost: Bool

    /// The keys and the code, or an error once the other side takes longer than `seconds`.
    func pair(within seconds: Double = 15) async throws -> PartyPairing.Keys {
        try await withThrowingTaskGroup(of: PartyPairing.Keys.self) { group in
            group.addTask { try await exchange() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw PartyLink.Failure.timeout
            }
            defer { group.cancelAll() }
            guard let keys = try await group.next() else { throw PartyLink.Failure.broken }
            return keys
        }
    }

    private func exchange() async throws -> PartyPairing.Keys {
        let mine = PartyPairing.Identity()
        let keys: PartyPairing.Keys?
        if isHost {
            try await connection.send(mine.hello.commitment)
            let guest = try await hello()
            try await connection.send(mine.hello.data)
            keys = PartyPairing.keys(mine, host: mine.hello, guest: guest)
        } else {
            let commitment = try await connection.receive(exactly: 32).content
            try await connection.send(mine.hello.data)
            let host = try await hello()
            guard host.commitment == commitment else { throw PartyLink.Failure.broken }
            keys = PartyPairing.keys(mine, host: host, guest: mine.hello)
        }
        guard let keys else { throw PartyLink.Failure.broken }
        return keys
    }

    private func hello() async throws -> PartyPairing.Hello {
        guard let hello = PartyPairing.Hello(try await connection.receive(exactly: PartyPairing.Hello.bytes).content)
        else { throw PartyLink.Failure.broken }
        return hello
    }

    /// Sends `messages` in order; returns after `.leaving` or once they end.
    func send(_ messages: AsyncStream<PartyMessage>, _ keys: PartyPairing.Keys) async throws {
        var cipher = PartyCipher(key: isHost ? keys.host : keys.guest)
        for await message in messages {
            let sealed = try cipher.seal(message.data)
            let length = withUnsafeBytes(of: UInt32(sealed.count).bigEndian) { Data($0) }
            try await connection.send(length + sealed, endOfStream: message == .leaving)
            if message == .leaving { return }
        }
    }

    /// Hands over what arrives until the connection ends or says something it must not.
    func receive(_ keys: PartyPairing.Keys, _ handle: @MainActor (PartyMessage) throws -> Void) async throws {
        var cipher = PartyCipher(key: isHost ? keys.guest : keys.host)
        while true {
            let length = try await connection.receive(exactly: 4).content.reduce(0) { $0 << 8 | Int($1) }
            guard (PartyCipher.overhead...PartyMessage.maxBytes + PartyCipher.overhead).contains(length) else { throw PartyLink.Failure.broken }
            let sealed = try await connection.receive(exactly: length).content
            guard let message = PartyMessage(try cipher.open(sealed)) else { throw PartyLink.Failure.broken }
            try handle(message)
        }
    }
}
#endif
