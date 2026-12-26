import Testing
@testable import TriGenius

// Pins `Analytics/StreamPlot.swift`. Expected values are hand-computed from the
// formulas in that file; a change to the smoothing or axis model must restate
// them here in the same commit.

private let power = StreamPlot.Metric(axis: .linear(1), framing: .fromZero,
                                      zones: nil, bridgesGaps: false)
/// Running pace: speed in m/s, inverted to s/km, below 0.5 m/s = standing still.
private let runPace = StreamPlot.Metric(axis: .inverse(scale: 1000, floor: 0.5),
                                        framing: .tight, zones: nil, bridgesGaps: false)
/// Power with zone bounds — z1 ends at 150 W, z5 starts above 400 W.
private let zoned = StreamPlot.Metric(axis: .linear(1), framing: .fromZero,
                                      zones: [150, 200, 300, 400], bridgesGaps: false)

/// The stream bucketed as the chart draws it — the whole workout unless a
/// `window` narrows it.
private func bucketed(_ values: [Double?], binSeconds: Int, metric: StreamPlot.Metric,
                      visibleSpan: Double, plotWidth: Double,
                      in window: ClosedRange<Double>? = nil) -> [StreamPlot.Segment] {
    StreamPlot.segments(runs: StreamPlot.runs(values: values, binSeconds: binSeconds, metric: metric),
                        binSeconds: binSeconds, metric: metric, visibleSpan: visibleSpan,
                        plotWidth: plotWidth, in: window ?? 0...Double(values.count * binSeconds))
}

private func heldSamples(_ values: [Double?], binSeconds: Int, metric: StreamPlot.Metric,
                         in window: ClosedRange<Double>) -> [Double] {
    StreamPlot.samples(runs: StreamPlot.runs(values: values, binSeconds: binSeconds, metric: metric),
                       in: window)
}

@Suite("StreamPlot bucketing")
struct StreamPlotBucketingTests {

    /// 600 bins × 50 s = 30000 s across 300 pt: 30000 × 4 / 300 / 50 = 8 bins per
    /// bucket, so 600 / 8 = 75 vertices.
    @Test func bucketSizeFollowsTheVisibleSpanPerPixel() {
        let values = [Double?](repeating: 100, count: 600)
        let segments = bucketed(values, binSeconds: 50, metric: power,
                                visibleSpan: 30000, plotWidth: 300)
        #expect(segments[0].vertices.count == 75)
    }

    /// Zoomed to a tenth of that span, the bucket floors at one stored bin —
    /// 3000 × 4 / 300 / 50 = 0.8, rounded to 0, clamped to 1 — so nothing is
    /// averaged away and every bin becomes its own vertex.
    @Test func zoomingInFloorsTheBucketAtOneStoredBin() {
        let values = [Double?](repeating: 100, count: 600)
        let segments = bucketed(values, binSeconds: 50, metric: power,
                                visibleSpan: 3000, plotWidth: 300)
        #expect(segments[0].vertices.count == 600)
    }

    /// Four 10 s bins into one bucket: mean 25, spread 10…40, centre at the
    /// midpoint of the first and last bin centres (5 and 35), and the bucket
    /// spans the bins' outer edges, 0…40.
    @Test func bucketCarriesMeanSpreadAndItsOwnSlice() {
        let segments = bucketed([10, 20, 30, 40], binSeconds: 10,
                                metric: power, visibleSpan: 40, plotWidth: 4)
        let v = segments[0].vertices[0]
        #expect(v.mean == 25)
        #expect(v.low == 10 && v.high == 40)
        #expect(v.offset == 20)
        #expect(v.start == 0 && v.end == 40)
    }

    /// 100 one-second bins, bucket 10 × 4 / 40 = 1: a 50…59 window builds the
    /// bins centred 50.5…58.5 plus one either side, 49.5 and 59.5 — 11 vertices,
    /// not 100.
    @Test func onlyTheVisibleBucketsAreBuilt() {
        let v = bucketed([Double?](repeating: 100, count: 100), binSeconds: 1, metric: power,
                         visibleSpan: 10, plotWidth: 40, in: 50...59)[0].vertices
        #expect(v.count == 11)
        #expect(v.first?.offset == 49.5 && v.last?.offset == 59.5)
    }

    /// Bucket 40 × 4 / 40 = 4 bins, counted from the run's start: panning the
    /// window from 21 s to 22 s leaves the first drawn bucket at 16…20.
    @Test func panningNeverMovesTheBucketBoundaries() {
        let values = [Double?](repeating: 100, count: 100)
        for window in [21.0...40.0, 22.0...41.0] {
            let v = bucketed(values, binSeconds: 1, metric: power,
                             visibleSpan: 40, plotWidth: 40, in: window)[0].vertices
            #expect(v.first?.start == 16 && v.first?.end == 20)
        }
    }

    /// A bin without a reading is not a pause while it stays inside
    /// `holdSeconds`: the last value is held across it, so the trace stays one
    /// run. Width 20 keeps the bucket at one bin, so each bin is its own vertex.
    @Test func aShortGapIsHeldAcross() {
        let segments = bucketed([100, 100, nil, 200, 200], binSeconds: 1,
                                metric: power, visibleSpan: 5, plotWidth: 20)
        #expect(segments.map(\.vertices.count) == [5])
        #expect(segments[0].vertices[2].mean == 100)   // the held reading
    }

    /// Past `holdSeconds` the silence is a real pause — 4 × 10 s = 40 s — so the
    /// run splits and the bins either side never share a bucket.
    @Test func aGapPastTheHoldBreaksTheTrace() {
        let values: [Double?] = [100, 100, nil, nil, nil, nil, 200, 200]
        let segments = bucketed(values, binSeconds: 10, metric: power,
                                visibleSpan: 80, plotWidth: 320)
        #expect(segments.map(\.vertices.count) == [2, 2])
    }

    /// Elevation holds across a pause however long it runs: one run, the held
    /// bin averaging in with the rest — (100 + 100 + 100 + 200 + 200) / 5.
    @Test func aBridgingMetricKeepsOneRunAcrossAGap() {
        let elevation = StreamPlot.Metric(axis: .linear(1), framing: .tight,
                                          zones: nil, bridgesGaps: true)
        let values: [Double?] = [100, 100, nil, 200, 200]
        let segments = bucketed(values, binSeconds: 60, metric: elevation,
                                visibleSpan: 300, plotWidth: 1)
        #expect(segments.count == 1)
        #expect(segments[0].vertices[0].mean == 140)
    }

    /// A pace bucket inverts: the slowest speed (2 m/s → 500 s/km) is the
    /// *highest* plot value, and `low`/`high` stay paired with their plot twins.
    @Test func paceBucketOrdersItsSpreadByPlotPosition() {
        let segments = bucketed([2, 4], binSeconds: 1, metric: runPace,
                                visibleSpan: 2, plotWidth: 1)
        let v = segments[0].vertices[0]
        #expect(v.mean == 3)                 // mean speed, not mean pace
        #expect(v.plot == 1000.0 / 3.0)
        #expect(v.low == 4 && v.high == 2)   // fastest first, in natural units
        #expect(v.plotLow == 250 && v.plotHigh == 500)
    }

    /// Below the floor the athlete is standing still: the bin is a gap, not a
    /// very slow one, so it breaks the trace instead of plotting a huge pace.
    @Test func aStoppedPaceBinIsAGap() {
        let segments = bucketed([3, 0.1, 3], binSeconds: 1, metric: runPace,
                                visibleSpan: 3, plotWidth: 3)
        #expect(segments.count == 2)
    }

    /// The zone is the one the bucket spent the most *time* in: three bins in
    /// zone 0 against one in zone 4.
    @Test func zoneIsTheOneHoldingMostBins() {
        let segments = bucketed([100, 100, 100, 500], binSeconds: 1,
                                metric: zoned, visibleSpan: 4, plotWidth: 1)
        #expect(segments[0].vertices[0].zone == 0)
    }

    /// Why dominance beats the mean: three easy bins and one hard surge average
    /// to 250 W — zone 2 — but the athlete rode zone 0 for three quarters of the
    /// bucket, and that is what the trace colours.
    @Test func dominantZoneDisagreesWithTheMean() {
        let segments = bucketed([100, 100, 100, 700], binSeconds: 1,
                                metric: zoned, visibleSpan: 4, plotWidth: 1)
        #expect(segments[0].vertices[0].mean == 250)
        #expect(segments[0].vertices[0].zone == 0)
    }

    /// An even split reads as the easier zone rather than flipping on rounding.
    @Test func aTiedBucketTakesTheLowerZone() {
        let segments = bucketed([100, 500], binSeconds: 1, metric: zoned,
                                visibleSpan: 2, plotWidth: 1)
        #expect(segments[0].vertices[0].zone == 0)
    }
}

@Suite("StreamPlot zone runs")
struct StreamPlotZoneRunTests {

    /// One bucket per bin, zones 0,0,4,4 — two stretches, meeting where the zone
    /// changes and together covering the whole 4 s.
    @Test func adjacentBucketsOfOneZoneMergeIntoAStretch() {
        let segments = bucketed([100, 100, 500, 500], binSeconds: 1,
                                metric: zoned, visibleSpan: 4, plotWidth: 16)
        let runs = StreamPlot.zoneRuns(of: segments)
        #expect(runs.map(\.zone) == [0, 4])
        #expect(runs[0].start == 0 && runs[0].end == 2)
        #expect(runs[1].start == 2 && runs[1].end == 4)
    }

    /// A recording gap ends the stretch even when the zone carries across it, so
    /// the ribbon never paints over a pause — 40 s of silence, past the hold.
    @Test func aStretchNeverSpansAGap() {
        let values: [Double?] = [100, nil, nil, nil, nil, 100]
        let segments = bucketed(values, binSeconds: 10, metric: zoned,
                                visibleSpan: 60, plotWidth: 240)
        let runs = StreamPlot.zoneRuns(of: segments)
        #expect(runs.map(\.zone) == [0, 0])
        #expect(runs[0].end == 10 && runs[1].start == 50)
    }

    /// Without a zone model there is nothing to colour: one stretch, no zone.
    @Test func noZoneModelIsOneStretch() {
        let segments = bucketed([100, 500], binSeconds: 1, metric: power,
                                visibleSpan: 2, plotWidth: 8)
        let runs = StreamPlot.zoneRuns(of: segments)
        #expect(runs.count == 1)
        #expect(runs[0].zone == nil)
    }
}

@Suite("StreamPlot time axis")
struct StreamPlotTimeTicksTests {

    /// 5 h = 18000 s: 1800 s would make ten intervals, 3600 s makes five.
    @Test func aLongRideTicksHourly() {
        let ticks = StreamPlot.timeTicks(in: 0...18000)
        #expect(ticks.step == 3600)
        #expect(ticks.values == [0, 3600, 7200, 10800, 14400, 18000])
    }

    /// 150 s zoomed in at 1:23:20: 30 s steps, placed on multiples of 30 — the
    /// first at 5010 s, never at the window's own edge.
    @Test func zoomedInTicksOnRoundSeconds() {
        let ticks = StreamPlot.timeTicks(in: 5000...5150)
        #expect(ticks.step == 30)
        #expect(ticks.values == [5010, 5040, 5070, 5100, 5130])
    }

    /// Past the round steps, whole hours: 17 h / 5 = 3.4 h, rounded up to 4 h.
    @Test func anIronmanTicksInWholeHours() {
        #expect(StreamPlot.timeTicks(in: 0...61200).step == 14400)
    }
}

@Suite("StreamPlot window samples")
struct StreamPlotSamplesTests {

    /// 10 s bins centred at 5, 15, 25: the empty middle bin holds the 100 before
    /// it, and a 0…15 window takes the first two centres.
    @Test func aWindowTakesTheHeldSamplesInside() {
        #expect(heldSamples([100, nil, 200], binSeconds: 10, metric: power,
                            in: 0...15) == [100, 100])
    }

    /// A stop on a pace axis is no sample — it would drag the average pace
    /// toward standing still.
    @Test func aStoppedPaceBinIsNoSample() {
        #expect(heldSamples([2, 0.1, 4], binSeconds: 10, metric: runPace,
                            in: 0...30) == [2, 4])
    }

    /// Speeds 2, held 2, 3 and a 0.2 m/s shuffle — which counts here though a
    /// pace axis drops it — over 10 s bins: (2 + 2 + 3 + 0.2) × 10 = 72 m.
    @Test func distanceIntegratesEveryRecordedSpeed() {
        #expect(StreamPlot.distance(speeds: [2, nil, 3, 0.2], binSeconds: 10, in: 0...40) == 72)
    }

    /// The speeds sum to 12 m, but 10 m were recorded. 1…3 s covers 3 m to 8.5 m, the
    /// second read halfway between 7 and 10.
    @Test @MainActor func aRecordedDistanceOutranksTheSpeeds() {
        let pace = WorkoutStreamModel(kind: .runPace, binSeconds: 1, values: [3, 3, 3, 3, nil],
                                      recordedDistance: RecordedDistance([0, 3, 7, nil, 10]))
        #expect(pace.distance(in: 0...5) == 10)
        #expect(pace.distance(in: 1...3) == 5.5)
        #expect(WorkoutStreamModel(kind: .runPace, binSeconds: 1, values: [3, 3, 3, 3]).distance(in: 0...4) == 12)
    }
}

@Suite("StreamPlot domain geometry")
struct StreamPlotDomainGeometryTests {

    /// A ribbon along the bottom sits above the floor whichever way the axis
    /// runs — on a reversed pace axis the floor is the *slow* end.
    @Test func fromFloorFollowsTheAxisDirection() {
        #expect(StreamPlot.Domain(lo: 0, hi: 200, reversed: false).fromFloor(0.1) == 20)
        #expect(StreamPlot.Domain(lo: 100, hi: 600, reversed: true).fromFloor(0.1) == 550)
    }
}

@Suite("StreamPlot domain")
struct StreamPlotDomainTests {

    /// An effort metric is read against zero, with 10 % headroom over the peak.
    @Test func effortFramesFromZero() {
        let domain = StreamPlot.domain(values: [100, 200, 300], metric: power)
        #expect(domain == StreamPlot.Domain(lo: 0, hi: 330, reversed: false))
    }

    /// An overdrawn W′ balance stays on the plot: the frame reaches below zero with the
    /// same 10 % headroom.
    @Test func effortBelowZeroExtendsTheFrame() {
        let domain = StreamPlot.domain(values: [20, 5, -10], metric: power)
        #expect(domain == StreamPlot.Domain(lo: -11, hi: 22, reversed: false))
    }

    /// A level metric tightens to the data, padded by the larger of 15 % of the
    /// spread (0.15 × 20 = 3) and 2 % of the peak (0.02 × 160 = 3.2) — so 3.2.
    @Test func levelFramesTight() {
        let hr = StreamPlot.Metric(axis: .linear(1), framing: .tight,
                                   zones: nil, bridgesGaps: false)
        let domain = StreamPlot.domain(values: [140, 160], metric: hr)
        #expect(domain == StreamPlot.Domain(lo: 136.8, hi: 163.2, reversed: false))
    }

    /// The pace axis reverses, and clips to the 98th percentile so one walk
    /// spike cannot squash the run. Over 3 samples (2, 2.5, 5 m/s → 500, 400,
    /// 200 s/km sorted 200/400/500) the p98 index is Int(0.98 × 2) = 1, so the
    /// 500 s/km walk is left outside the domain.
    @Test func paceReversesAndClipsTheWalkSpike() {
        let domain = StreamPlot.domain(values: [2, 2.5, 5], metric: runPace)
        #expect(domain.reversed)
        #expect(domain.hi == 400 + 0.15 * (400 - 200))
        #expect(domain.bounds == [430, 170])
    }

    /// Running form leaves the odd stride out at both ends: over 100…200 the axis
    /// spans the 2nd (102) to the 98th percentile (198), padded by 0.15 × 96 = 14.4.
    @Test func runningFormFramesTheTypicalStrides() {
        let form = StreamPlot.Metric(axis: .linear(1), framing: .typical,
                                     zones: nil, bridgesGaps: false)
        let domain = StreamPlot.domain(values: (100...200).map(Double.init), metric: form)
        #expect(domain == StreamPlot.Domain(lo: 102 - 0.15 * 96, hi: 198 + 0.15 * 96, reversed: false))
    }

    /// A near-flat stretch widens to `minSpan` around its centre before the
    /// padding: 140…150 is 10 wide, so 10 is added each side → 130…160, then
    /// padded by max(0.15 × 30, 0.02 × 160) = 4.5.
    @Test func aFlatStretchWidensToTheMinimumSpan() {
        let hr = StreamPlot.Metric(axis: .linear(1), framing: .tight,
                                   zones: nil, bridgesGaps: false, minSpan: 30)
        let domain = StreamPlot.domain(values: [140, 150], metric: hr)
        #expect(domain == StreamPlot.Domain(lo: 125.5, hi: 164.5, reversed: false))
    }

    /// No usable samples must not produce an empty or infinite scale.
    @Test func anEmptyStreamStillYieldsAScale() {
        #expect(StreamPlot.domain(values: [nil, nil], metric: power)
                == StreamPlot.Domain(lo: 0, hi: 1, reversed: false))
    }

    /// Mapping one metric onto another's plot: the source's midpoint lands on
    /// the target's midpoint.
    @Test func rescaleMapsDomainOntoDomain() {
        let scale = StreamPlot.Rescale(source: .init(lo: 100, hi: 300, reversed: false),
                                       target: .init(lo: 0, hi: 50, reversed: false))
        #expect(scale(200) == 25)
    }

    /// A flat source has no span to map — everything sits on the target's floor
    /// rather than dividing by zero.
    @Test func rescaleOfAFlatSourceSitsOnTheFloor() {
        let scale = StreamPlot.Rescale(source: .init(lo: 7, hi: 7, reversed: false),
                                       target: .init(lo: 10, hi: 50, reversed: false))
        #expect(scale(7) == 10)
    }
}
