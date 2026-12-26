import Testing
@testable import TriGenius

// Pins for `WhatsNew`. Update alongside Analytics/WhatsNew.swift.

private let releases = ["0.9.0", "0.10.0", "1.0.0"].map { WhatsNew.Release(version: $0, features: []) }
private func unseen(from lastSeen: String?, to current: String, isUpdate: Bool = true) -> [String] {
    WhatsNew.unseen(releases, lastSeen: lastSeen, current: current, isUpdate: isUpdate).map(\.version)
}

@Test func versionsCompareByNumber() {
    #expect(WhatsNew.isNewer("0.10.0", than: "0.9.9"))
    #expect(WhatsNew.isNewer("1.0.1", than: "1.0"))
    #expect(!WhatsNew.isNewer("1.0.0", than: "1.0"))
    #expect(!WhatsNew.isNewer("0.9", than: "0.10"))
}

@Test func anUpdateShowsWhatItBrought() {
    #expect(unseen(from: "0.9.0", to: "0.10.0") == ["0.10.0"])
    // Skipped versions come along, newest first; one not installed yet does not.
    #expect(unseen(from: "0.8.0", to: "0.10.0") == ["0.10.0", "0.9.0"])
}

@Test func nothingIsShownTwice() {
    #expect(unseen(from: "0.10.0", to: "0.10.0") == [])
    // A version without an entry, and an older build installed over a newer one.
    #expect(unseen(from: "0.10.0", to: "0.11.0") == [])
    #expect(unseen(from: "1.0.0", to: "0.10.0") == [])
}

@Test func onlyAnUpdateHasNews() {
    #expect(unseen(from: nil, to: "0.9.0", isUpdate: false) == [])
    // From a version that did not remember itself.
    #expect(unseen(from: nil, to: "0.9.0", isUpdate: true) == ["0.9.0"])
}
