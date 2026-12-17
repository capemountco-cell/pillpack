import XCTest
@testable import PillpackKit

final class StatsInsightTests: XCTestCase {
    func testBasics() {
        XCTAssertEqual(Stats.mean([1, 2, 3, 4])!, 2.5)
        XCTAssertEqual(Stats.variance([2, 4, 4, 4, 5, 5, 7, 9])!, 4.571428, accuracy: 1e-5)
        XCTAssertNil(Stats.mean([]))
        XCTAssertNil(Stats.variance([1]))
    }

    func testCorrelations() {
        let x: [Double] = [1, 2, 3, 4, 5, 6]
        XCTAssertEqual(Stats.pearson(x, x.map { 2 * $0 + 1 })!, 1, accuracy: 1e-12)
        XCTAssertEqual(Stats.pearson(x, x.map { -$0 })!, -1, accuracy: 1e-12)
        XCTAssertNil(Stats.pearson(x, [1, 1, 1, 1, 1, 1]))
        // Monotonic but non-linear: Spearman is exactly 1.
        XCTAssertEqual(Stats.spearman(x, x.map { exp($0) })!, 1, accuracy: 1e-12)
        XCTAssertEqual(Stats.ranks([10, 20, 20, 30]), [1, 2.5, 2.5, 4])
    }

    func testTDistributionAgainstKnownValues() {
        // t = 2.228, df = 10 → two-sided p ≈ 0.05
        XCTAssertEqual(Stats.studentTTwoSidedP(t: 2.228, df: 10), 0.05, accuracy: 0.001)
        // t = 1.96 with large df → ≈ 0.05
        XCTAssertEqual(Stats.studentTTwoSidedP(t: 1.96, df: 100_000), 0.05, accuracy: 0.001)
        XCTAssertEqual(Stats.studentTTwoSidedP(t: 0, df: 5), 1, accuracy: 1e-9)
        // t = 3.707, df = 6 → p ≈ 0.01
        XCTAssertEqual(Stats.studentTTwoSidedP(t: 3.707, df: 6), 0.01, accuracy: 0.0005)
    }

    func testWelch() {
        let a: [Double] = [27.5, 21.0, 19.0, 23.6, 17.0, 17.9, 16.9, 20.1, 21.9, 22.6, 23.1, 19.6, 19.0, 21.7, 21.4]
        let b: [Double] = [27.1, 22.0, 20.8, 23.4, 23.4, 23.5, 25.8, 22.0, 24.8, 20.2, 21.9, 22.1, 22.9, 20.5, 24.4]
        let t = Stats.welchTTest(a, b)!
        // Reference (Wikipedia Welch example 1): t = -2.46, df ≈ 24.99, p ≈ 0.021
        XCTAssertEqual(t.t, -2.46, accuracy: 0.01)
        XCTAssertEqual(t.df, 24.99, accuracy: 0.05)
        XCTAssertEqual(t.p, 0.021, accuracy: 0.002)
    }

    func testRegressionAndBH() {
        let r = Stats.linearRegression([0, 1, 2, 3], [1, 3, 5, 7])!
        XCTAssertEqual(r.slope, 2, accuracy: 1e-12)
        XCTAssertEqual(r.intercept, 1, accuracy: 1e-12)
        XCTAssertEqual(r.rSquared, 1, accuracy: 1e-12)
        let q = Stats.benjaminiHochberg([0.01, 0.04, 0.03, 0.005])
        XCTAssertEqual(q[3], 0.02, accuracy: 1e-12)
        XCTAssertEqual(q[0], 0.02, accuracy: 1e-12)
        XCTAssertEqual(q[2], 0.04, accuracy: 1e-12)
        XCTAssertEqual(q[1], 0.04, accuracy: 1e-12)
    }

    func days(_ n: Int) -> [LocalDate] {
        let s = LocalDate(year: 2026, month: 9, day: 1)
        return (0..<n).map { s.adding(days: $0) }
    }

    func testAssociationFoundWithCaveats() {
        let med = UUID()
        let ds = days(40)
        var taken: [LocalDate: Bool] = [:]
        var mood: [LocalDate: Double] = [:]
        for (i, d) in ds.enumerated() {
            let took = i % 3 != 0
            taken[d] = took
            mood[d] = (took ? 4 : 2) + Double(i % 2) * 0.3
        }
        let out = InsightEngine.associations(taken: [med: taken], medicationNames: [med: "Sertraline"],
                                             series: [DailySeries(key: "mood", name: "Mood", higherIsBetter: true, values: mood)])
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue(out[0].title.contains("better"))
        XCTAssertEqual(out[0].caveats, InsightEngine.associationCaveats)
        XCTAssertLessThan(out[0].qValue ?? 1, 0.1)
    }

    func testNoAssociationFromNoise() {
        let med = UUID()
        let ds = days(60)
        var rng = SplitMix(seed: 42)
        var taken: [LocalDate: Bool] = [:]
        var series: [DailySeries] = []
        for d in ds { taken[d] = rng.next() % 2 == 0 }
        for k in 0..<10 {
            var v: [LocalDate: Double] = [:]
            for d in ds { v[d] = Double(rng.next() % 1000) / 100 }
            series.append(DailySeries(key: "m\(k)", name: "Metric \(k)", higherIsBetter: true, values: v))
        }
        let out = InsightEngine.associations(taken: [med: taken], medicationNames: [med: "X"], series: series)
        XCTAssertTrue(out.isEmpty, "random data should not produce findings after FDR correction: \(out.map(\.title))")
    }

    func testTooLittleDataGivesNothing() {
        let med = UUID()
        let ds = days(8)
        let taken = Dictionary(uniqueKeysWithValues: ds.enumerated().map { ($1, $0 % 2 == 0) })
        let mood = Dictionary(uniqueKeysWithValues: ds.enumerated().map { ($1, $0 % 2 == 0 ? 5.0 : 1.0) })
        XCTAssertTrue(InsightEngine.associations(taken: [med: taken], medicationNames: [med: "X"],
                                                 series: [DailySeries(key: "mood", name: "Mood", higherIsBetter: true, values: mood)]).isEmpty)
    }

    func testTrend() {
        var daily: [LocalDate: AdherenceSummary] = [:]
        for (i, d) in days(28).enumerated() {
            var s = AdherenceSummary()
            for j in 0..<10 { s.add(j < i / 3 + 1 ? .taken(at: Date(), onTime: true) : .missed) }
            daily[d] = s
        }
        let t = InsightEngine.adherenceTrend(daily)
        XCTAssertEqual(t?.title, "Adherence is improving")
        XCTAssertNil(InsightEngine.adherenceTrend([:]))
    }

    func testDayPartPattern() {
        var m = AdherenceSummary(); var e = AdherenceSummary()
        for i in 0..<20 { m.add(.taken(at: Date(), onTime: true)); e.add(i < 10 ? .missed : .taken(at: Date(), onTime: true)) }
        let p = InsightEngine.dayPartPattern([.morning: m, .evening: e])
        XCTAssertEqual(p?.title, "Evening doses are the easiest to miss")
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
