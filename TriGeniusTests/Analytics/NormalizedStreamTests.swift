import Testing
@testable import TriGenius

// Pins the one normalization core: 30-s rolling mean → 4th power → time-weighted
// mean → 4th root.

@Test func normalized_constantStreamIsItself() {
    let samples = Array(repeating: (value: 200.0, seconds: 1.0), count: 60)
    #expect(abs(NormalizedStream.normalized(samples)! - 200) < 1e-9)
}

@Test func normalized_weighsTheHarderHalfUp() {
    // Rolling means 100 and 200, 30 s each: ((100⁴ + 200⁴) / 2)^¼ = (8.5e8)^¼ = 170.748.
    let n = NormalizedStream.normalized([(value: 100, seconds: 30), (value: 200, seconds: 30)])
    #expect(abs(n! - 170.748) < 0.001)
}

@Test func normalized_isIndependentOfTheSampleRate() {
    let coarse = NormalizedStream.normalized(Array(repeating: (value: 250.0, seconds: 5.0), count: 24))
    let fine = NormalizedStream.normalized(Array(repeating: (value: 250.0, seconds: 1.0), count: 120))
    #expect(abs(coarse! - fine!) < 1e-9)
}

@Test func normalized_underOneWindowIsNil() {
    #expect(NormalizedStream.normalized(Array(repeating: (value: 200.0, seconds: 1.0), count: 29)) == nil)
    #expect(NormalizedStream.normalized([]) == nil)
}

@Test func expanded_keepsStopsAndClampsGaps() {
    // 2 s + a 1-s stop + a 45-s gap clamped to 30 + a 0.2-s reading held for 1.
    let out = NormalizedStream.expanded([(value: 100, seconds: 2), (value: 0, seconds: 1),
                                         (value: 150, seconds: 45), (value: 120, seconds: 0.2)])
    #expect(out.count == 34)
    #expect(out[2] == 0)
    #expect(out[33] == 120)
}
