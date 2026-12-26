import Testing
@testable import TriGenius

struct SpanGridTests {
    @Test func linesFillInOrder() {
        #expect(SpanGrid.lines([2, 1, 1, 1, 1, 2, 4], columns: 4, balanced: true) == [0..<3, 3..<6, 6..<7])
        #expect(SpanGrid.lines([], columns: 4, balanced: true).isEmpty)
    }

    /// Four tiles in three columns: two by two rather than one alone in the second line.
    @Test func balancedSpreadsTheEmptyColumns() {
        #expect(SpanGrid.lines([1, 1, 1, 1], columns: 3, balanced: true) == [0..<2, 2..<4])
        #expect(SpanGrid.lines([1, 1, 1, 1], columns: 3, balanced: false) == [0..<3, 3..<4])
    }

    /// Of equally good breaks the fuller line comes first.
    @Test func tiesFillTheFirstLine() {
        #expect(SpanGrid.lines([1, 1, 1], columns: 2, balanced: true) == [0..<2, 2..<3])
    }
}
