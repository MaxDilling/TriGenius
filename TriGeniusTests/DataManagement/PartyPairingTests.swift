import CryptoKit
import Foundation
import Testing
@testable import TriGenius

// The keys and code of a party (`PartyPairing`), its encryption and its messages.

@Test func bothSidesGetTheSameCodeAndKeys() throws {
    let host = PartyPairing.Identity(), guest = PartyPairing.Identity()
    let a = try #require(PartyPairing.keys(host, host: host.hello, guest: guest.hello))
    let b = try #require(PartyPairing.keys(guest, host: host.hello, guest: guest.hello))
    #expect(a.code == b.code)
    #expect(a.code.count == 6 && a.code.allSatisfy(\.isNumber))
    #expect(a.host == b.host && a.guest == b.guest)
    #expect(a.host != a.guest)
}

/// Somebody in between holds other keys with each side: the messages of one don't open with the other's.
@Test func somebodyInBetweenIsNoticed() throws {
    let host = PartyPairing.Identity(), guest = PartyPairing.Identity(), between = PartyPairing.Identity()
    let a = try #require(PartyPairing.keys(host, host: host.hello, guest: between.hello))
    let b = try #require(PartyPairing.keys(guest, host: between.hello, guest: guest.hello))
    #expect(a.host != b.host)
    #expect(PartyPairing.keys(between, host: host.hello, guest: guest.hello) == nil)
    var out = PartyCipher(key: a.host), into = PartyCipher(key: b.host)
    let sealed = try out.seal(Data([1]))
    #expect(throws: (any Error).self) { try into.open(sealed) }
}

@Test func aCommitmentHoldsTheHostToItsKey() {
    let host = PartyPairing.Identity().hello
    #expect(PartyPairing.Hello(host.data) == host)
    #expect(PartyPairing.Hello(host.data)?.commitment == host.commitment)
    #expect(PartyPairing.Hello(key: host.key, nonce: Data(count: 32)).commitment != host.commitment)
    #expect(PartyPairing.Hello(Data(count: 63)) == nil)
}

@Test func aKeyThatIsNoneMakesNoParty() {
    let host = PartyPairing.Identity()
    #expect(PartyPairing.keys(host, host: host.hello, guest: .init(key: Data(count: 32), nonce: Data(count: 32))) == nil)
}

@Test func messagesOpenOnceAndInOrder() throws {
    let key = SymmetricKey(size: .bits256)
    var out = PartyCipher(key: key), into = PartyCipher(key: key)
    let first = try out.seal(Data([1, 2])), second = try out.seal(Data([3]))
    #expect(try into.open(first) == Data([1, 2]))
    var repeated = into
    #expect(throws: (any Error).self) { try repeated.open(first) }
    #expect(try into.open(second) == Data([3]))
    var changed = try out.seal(Data([4]))
    changed[changed.startIndex] ^= 1
    #expect(throws: (any Error).self) { try into.open(changed) }
    #expect(throws: (any Error).self) { try into.open(Data([1])) }
}

@Test func messagesSurviveTheWay() {
    for message in [PartyMessage.confirmed, .summary(Data([7, 8])), .page(5), .held(true), .held(false), .leaving, .alive] {
        #expect(PartyMessage(message.data) == message)
    }
}

@Test func unknownMessagesAreNone() {
    for bytes in [[], [0], [1, 1], [2], [3], [3, 1, 1], [4], [5, 0], [99]] as [[UInt8]] {
        #expect(PartyMessage(Data(bytes)) == nil)
    }
    #expect(PartyMessage(Data([2]) + Data(count: PartyMessage.maxBytes)) == nil)
}
