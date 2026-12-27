import Testing
@testable import TriGenius

@Test func median_isTheMiddleValue_ofAnEvenCountTheMeanOfBoth() {
    #expect([Double]().median == nil)
    #expect([7.0].median == 7)
    #expect([9.0, 1, 5].median == 5)
    #expect([9.0, 1, 5, 4].median == 4.5)
}
