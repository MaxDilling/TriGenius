import Testing
@testable import TriGenius

@Test func costKeepsFractionsOfACent() {
    #expect(USD.string(0) == "$0.00")
    #expect(USD.string(0.00003) == "<$0.0001")
    #expect(USD.string(0.00014) == "$0.0001")
    #expect(USD.string(0.00423) == "$0.0042")
    #expect(USD.string(0.0534) == "$0.053")
    #expect(USD.string(0.1249) == "$0.12")
    #expect(USD.string(12.34) == "$12.34")
}
