#if os(iOS)
import Foundation
import Network
import Observation

// MARK: - Party session
//
// One party from looking around to its end. The other athlete's summary lives in `phase`
// alone, in memory: no store, settings, log or prompt ever sees it, and it is gone with the
// phase. Advertising and browsing run only between `look()` and `close()`.

@MainActor @Observable
final class PartySession {
    enum Phase: Equatable {
        /// Showing what will be shared, and the parties nearby.
        case lobby
        case hosting
        case joining(String)
        /// Both show `code`; `isConfirmed` once this athlete said it matches.
        case comparing(code: String, isConfirmed: Bool)
        case watching(PartyComparison)
        case ended(End)
    }

    enum End: Equatable {
        case left(String), lost, declined, otherCode, unreachable, background
        /// The other device writes a newer (true) or older summary than this one reads.
        case version(isNewer: Bool)
        case unreadable, otherDays
    }

    private(set) var phase = Phase.lobby
    private(set) var offers: [PartyOffer] = []
    /// This app may not use the local network.
    private(set) var isDenied = false
    /// Which side this device's athlete is on: the host stands on the left on both.
    private(set) var side = PartyComparison.Side.left
    private(set) var page = 0
    private(set) var isHeldByOther = false

    private var mine: PartySummary?
    private var searching: Task<Void, Never>?
    private var party: Task<Void, Never>?
    private var outgoing: AsyncStream<PartyMessage>.Continuation?
    private var otherConfirmed = false
    private var lastHeard = Date.now
    /// Counts the attempts, so one still closing down can't touch the next.
    private var round = 0

    private static let silence = 12.0

    // MARK: Finding each other

    /// Looks for parties nearby.
    func look() {
        guard searching == nil, party == nil else { return }
        phase = .lobby
        round += 1
        searching = Task {
            try? await PartyLink.browse(onProblem: { [weak self] in self?.isDenied = $0 == .notAllowed },
                                        onChange: { [weak self] in
                                            self?.offers = $0
                                            self?.isDenied = false
                                        })
        }
    }

    private func stopLooking() {
        searching?.cancel()
        (searching, offers) = (nil, [])
    }

    func open(sharing summary: PartySummary) {
        stopLooking()
        reset(summary, .left)
        phase = .hosting
        party = Task {
            // A device that fails to pair doesn't end the wait for the right one.
            while !Task.isCancelled, phase == .hosting {
                do {
                    try await PartyLink.host(summary, onProblem: { [weak self] in self?.isDenied = $0 == .notAllowed }) { [weak self] connection in
                        guard let self, phase == .hosting else { return }
                        await serve(PartyChannel(connection: connection, isHost: true))
                        // Leaves the listener once a party has been held on it.
                        if phase != .hosting { party?.cancel() }
                    }
                } catch {
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            if !Task.isCancelled { party = nil }
        }
    }

    func join(_ offer: PartyOffer, sharing summary: PartySummary) {
        guard offer.version == PartySummary.version else {
            stopLooking()
            return end(.version(isNewer: offer.version > PartySummary.version))
        }
        stopLooking()
        reset(summary, .right)
        phase = .joining(offer.name)
        party = Task {
            try? await PartyLink.join(offer) { await serve(PartyChannel(connection: $0, isHost: false)) }
            guard !Task.isCancelled else { return }
            if case .joining = phase { end(.unreachable) }
            party = nil
        }
    }

    private func reset(_ summary: PartySummary, _ side: PartyComparison.Side) {
        (mine, self.side, page, isHeldByOther, otherConfirmed) = (summary, side, 0, false, false)
        round += 1
    }

    // MARK: Holding the party

    private func serve(_ channel: PartyChannel) async {
        guard let keys = try? await channel.pair(), !Task.isCancelled else { return }
        // While the keys were exchanged another device may have been faster.
        switch phase {
        case .hosting, .joining: phase = .comparing(code: keys.code, isConfirmed: false)
        default: return
        }
        let (messages, outgoing) = AsyncStream.makeStream(of: PartyMessage.self)
        self.outgoing = outgoing
        lastHeard = .now
        let round = round
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await channel.send(messages, keys) }
                group.addTask { try await channel.receive(keys) { message in
                        guard round == self.round else { throw CancellationError() }
                        try self.handle(message)
                    } }
                group.addTask {
                    while true {
                        try await Task.sleep(for: .seconds(3))
                        try await self.stayAlive()
                    }
                }
                // Whichever ends first ends the party.
                defer { group.cancelAll() }
                try await group.next()
            }
        } catch {}
        guard round == self.round else { return }
        self.outgoing = nil
        end(.lost)
    }

    private func stayAlive() throws {
        guard Date.now.timeIntervalSince(lastHeard) < Self.silence else { throw PartyLink.Failure.timeout }
        outgoing?.yield(.alive)
    }

    /// The code on both devices is the same: from here on the summaries may be exchanged.
    func confirm() {
        guard case .comparing(let code, false) = phase else { return }
        phase = .comparing(code: code, isConfirmed: true)
        outgoing?.yield(.confirmed)
        shareIfBothConfirmed()
    }

    private func shareIfBothConfirmed() {
        guard otherConfirmed, case .comparing(_, true) = phase, let data = try? mine?.encoded() else { return }
        outgoing?.yield(.summary(data))
    }

    private func handle(_ message: PartyMessage) throws {
        lastHeard = .now
        switch message {
        case .alive: break
        case .leaving:
            switch phase {
            case .watching(let comparison): end(.left(side == .left ? comparison.right.name : comparison.left.name))
            default: end(.declined)
            }
            throw CancellationError()
        case .confirmed:
            guard !otherConfirmed, case .comparing = phase else { throw PartyLink.Failure.broken }
            otherConfirmed = true
            shareIfBothConfirmed()
        case .summary(let data):
            guard otherConfirmed, case .comparing(_, true) = phase, let mine else { throw PartyLink.Failure.broken }
            try start(mine, data)
        case .page(let index):
            guard case .watching(let comparison) = phase, comparison.pages.indices.contains(index) else { throw PartyLink.Failure.broken }
            page = index
            // Both devices follow the host's order, or two taps at once would swap their pages.
            if side == .left { outgoing?.yield(.page(index)) }
        case .held(let isHeld): isHeldByOther = isHeld
        }
    }

    private func start(_ mine: PartySummary, _ data: Data) throws {
        do {
            let theirs = try PartySummary.read(data)
            guard let comparison = side == .left ? PartyComparison(left: mine, right: theirs) : PartyComparison(left: theirs, right: mine)
            else { return stop(.otherDays) }
            phase = .watching(comparison)
        } catch PartySummary.Failure.version(let version) {
            stop(.version(isNewer: version > PartySummary.version))
        } catch {
            stop(.unreadable)
        }
    }

    func turn(to index: Int) {
        guard case .watching(let comparison) = phase, comparison.pages.indices.contains(index) else { return }
        if side == .left { page = index }
        outgoing?.yield(.page(index))
    }

    func hold(_ isHeld: Bool) {
        if case .watching = phase { outgoing?.yield(.held(isHeld)) }
    }

    // MARK: Ending

    /// Ends the party on both devices.
    func stop(_ reason: End) {
        if let outgoing {
            outgoing.yield(.leaving)
            outgoing.finish()
        } else {
            party?.cancel()
        }
        end(reason)
    }

    /// The first reason stands.
    private func end(_ reason: End) {
        if case .ended = phase { return }
        phase = .ended(reason)
        mine = nil
    }

    /// Back to looking around, from an ended party or a cancelled wait.
    func restart() {
        if phase == .hosting { party?.cancel() }
        party = nil
        look()
    }

    func close() {
        stopLooking()
        stop(.declined)
    }
}
#endif
