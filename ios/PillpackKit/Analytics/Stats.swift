import Foundation

/// Small, dependency-free statistics used by the insight engine.
public enum Stats {
    public static func mean(_ x: [Double]) -> Double? {
        x.isEmpty ? nil : x.reduce(0, +) / Double(x.count)
    }

    /// Sample variance (n − 1).
    public static func variance(_ x: [Double]) -> Double? {
        guard x.count > 1, let m = mean(x) else { return nil }
        return x.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(x.count - 1)
    }

    public static func standardDeviation(_ x: [Double]) -> Double? {
        variance(x).map { $0.squareRoot() }
    }

    /// Pearson correlation coefficient. nil if either series is constant or too short.
    public static func pearson(_ x: [Double], _ y: [Double]) -> Double? {
        guard x.count == y.count, x.count >= 3, let mx = mean(x), let my = mean(y) else { return nil }
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in x.indices {
            let dx = x[i] - mx, dy = y[i] - my
            sxy += dx * dy
            sxx += dx * dx
            syy += dy * dy
        }
        guard sxx > 0, syy > 0 else { return nil }
        return max(-1, min(1, sxy / (sxx * syy).squareRoot()))
    }

    /// Ranks with ties given their average rank (1-based).
    public static func ranks(_ x: [Double]) -> [Double] {
        let order = x.indices.sorted { x[$0] < x[$1] }
        var r = [Double](repeating: 0, count: x.count)
        var i = 0
        while i < order.count {
            var j = i
            while j + 1 < order.count && x[order[j + 1]] == x[order[i]] { j += 1 }
            let avg = Double(i + j) / 2 + 1
            for k in i...j { r[order[k]] = avg }
            i = j + 1
        }
        return r
    }

    /// Spearman rank correlation (robust to outliers and non-linear monotonic relationships).
    public static func spearman(_ x: [Double], _ y: [Double]) -> Double? {
        pearson(ranks(x), ranks(y))
    }

    /// Two-sided p-value for a correlation coefficient with n pairs.
    public static func correlationPValue(r: Double, n: Int) -> Double? {
        guard n > 2 else { return nil }
        if abs(r) >= 1 { return 0 }
        let df = Double(n - 2)
        let t = r * (df / (1 - r * r)).squareRoot()
        return studentTTwoSidedP(t: t, df: df)
    }

    public struct TTest: Hashable, Sendable {
        public var t: Double
        public var df: Double
        public var p: Double
        public var meanDifference: Double
        /// Cohen's d using the pooled standard deviation.
        public var effectSize: Double
    }

    /// Welch's unequal-variance t-test (a − b).
    public static func welchTTest(_ a: [Double], _ b: [Double]) -> TTest? {
        guard a.count >= 2, b.count >= 2, let ma = mean(a), let mb = mean(b),
              let va = variance(a), let vb = variance(b) else { return nil }
        let na = Double(a.count), nb = Double(b.count)
        let se2 = va / na + vb / nb
        let diff = ma - mb
        let pooled = (((na - 1) * va + (nb - 1) * vb) / (na + nb - 2)).squareRoot()
        let d = pooled > 0 ? diff / pooled : 0
        guard se2 > 0 else {
            return TTest(t: diff == 0 ? 0 : .infinity, df: na + nb - 2, p: diff == 0 ? 1 : 0, meanDifference: diff, effectSize: d)
        }
        let t = diff / se2.squareRoot()
        let df = (se2 * se2) / ((va / na) * (va / na) / (na - 1) + (vb / nb) * (vb / nb) / (nb - 1))
        return TTest(t: t, df: df, p: studentTTwoSidedP(t: t, df: df), meanDifference: diff, effectSize: d)
    }

    /// Two-sided p-value of Student's t distribution: I_{df/(df+t²)}(df/2, 1/2).
    public static func studentTTwoSidedP(t: Double, df: Double) -> Double {
        guard df > 0, t.isFinite else { return t.isFinite ? 1 : 0 }
        let x = df / (df + t * t)
        return max(0, min(1, regularizedIncompleteBeta(a: df / 2, b: 0.5, x: x)))
    }

    /// Regularized incomplete beta function I_x(a, b) via Lentz's continued fraction.
    public static func regularizedIncompleteBeta(a: Double, b: Double, x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let lnFront = lgamma(a + b) - lgamma(a) - lgamma(b) + a * log(x) + b * log(1 - x)
        let front = exp(lnFront)
        if x < (a + 1) / (a + b + 2) {
            return front * betaContinuedFraction(a: a, b: b, x: x) / a
        }
        return 1 - front * betaContinuedFraction(a: b, b: a, x: 1 - x) / b
    }

    private static func betaContinuedFraction(a: Double, b: Double, x: Double) -> Double {
        let tiny = 1e-300, eps = 1e-14
        let qab = a + b, qap = a + 1, qam = a - 1
        var c = 1.0
        var d = 1 - qab * x / qap
        if abs(d) < tiny { d = tiny }
        d = 1 / d
        var h = d
        for m in 1...300 {
            let md = Double(m), m2 = 2 * md
            var aa = md * (b - md) * x / ((qam + m2) * (a + m2))
            d = 1 + aa * d; if abs(d) < tiny { d = tiny }
            c = 1 + aa / c; if abs(c) < tiny { c = tiny }
            d = 1 / d
            h *= d * c
            aa = -(a + md) * (qab + md) * x / ((a + m2) * (qap + m2))
            d = 1 + aa * d; if abs(d) < tiny { d = tiny }
            c = 1 + aa / c; if abs(c) < tiny { c = tiny }
            d = 1 / d
            let del = d * c
            h *= del
            if abs(del - 1) < eps { break }
        }
        return h
    }

    public struct Regression: Hashable, Sendable {
        public var slope: Double
        public var intercept: Double
        public var rSquared: Double
    }

    /// Ordinary least squares y = intercept + slope · x.
    public static func linearRegression(_ x: [Double], _ y: [Double]) -> Regression? {
        guard x.count == y.count, x.count >= 3, let mx = mean(x), let my = mean(y) else { return nil }
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in x.indices {
            sxy += (x[i] - mx) * (y[i] - my)
            sxx += (x[i] - mx) * (x[i] - mx)
            syy += (y[i] - my) * (y[i] - my)
        }
        guard sxx > 0 else { return nil }
        let slope = sxy / sxx
        let r2 = syy > 0 ? (sxy * sxy) / (sxx * syy) : 0
        return Regression(slope: slope, intercept: my - slope * mx, rSquared: r2)
    }

    /// Benjamini–Hochberg adjusted p-values (q-values), same order as the input.
    /// Used because the insight engine tests many medication × measurement pairs at once.
    public static func benjaminiHochberg(_ p: [Double]) -> [Double] {
        let n = p.count
        guard n > 0 else { return [] }
        let order = p.indices.sorted { p[$0] < p[$1] }
        var q = [Double](repeating: 1, count: n)
        var running = 1.0
        for rank in stride(from: n, through: 1, by: -1) {
            let i = order[rank - 1]
            running = min(running, p[i] * Double(n) / Double(rank))
            q[i] = min(1, running)
        }
        return q
    }
}
