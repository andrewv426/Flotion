import Foundation

/// A Gregorian calendar date stored as a whole day count from 1970-01-01 (Howard Hinnant's algorithm).
/// Pure integer math keeps parsing and ticks fast and independent of local time zones or locales.
struct LanesDate: Sendable, Equatable, Comparable {
    var days: Int64

    static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func < (lhs: LanesDate, rhs: LanesDate) -> Bool { lhs.days < rhs.days }

    /// Parses strict ISO `YYYY-MM-DD` dates with valid Gregorian calendar months and days.
    static func parse(_ raw: String) -> LanesDate? {
        let chars = Array(raw.utf8)
        guard chars.count == 10, chars[4] == 45, chars[7] == 45 else { return nil }
        guard let y = parseDigits(chars, 0..<4),
              let m = parseDigits(chars, 5..<7),
              let d = parseDigits(chars, 8..<10) else { return nil }
        guard (1...9999).contains(y), (1...12).contains(m) else { return nil }
        guard (1...daysInMonth(year: y, month: m)).contains(d) else { return nil }
        return LanesDate(days: daysFromCivil(year: y, month: m, day: d))
    }

    /// True when the string looks like a date attempt (`YYYY-M-D` with hyphens) rather than a number.
    static func looksLikeDate(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0].count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    func civil() -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        var y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        if m <= 2 { y += 1 }
        return (Int(y), Int(m), Int(d))
    }

    static func from(year: Int, month: Int, day: Int) -> LanesDate {
        LanesDate(days: daysFromCivil(year: year, month: month, day: day))
    }

    static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: 31
        case 4, 6, 9, 11: 30
        case 2: isLeapYear(year) ? 29 : 28
        default: 0
        }
    }

    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(year) - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let m = Int64(month)
        let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + Int64(day) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func parseDigits(_ bytes: [UInt8], _ range: Range<Int>) -> Int? {
        var value = 0
        for i in range {
            let b = bytes[i]
            guard b >= 48, b <= 57 else { return nil }
            value = value * 10 + Int(b - 48)
        }
        return value
    }
}

/// Shared axis value domain (numeric or calendar dates, never mixed in one figure).
enum LanesAxisKind: String, Sendable, Equatable {
    case number
    case date
}

struct LanesTick: Sendable, Equatable {
    var value: Double
    var label: String
}

enum LanesAxisMath {
    /// Negative ticks use the true minus sign, as the plot axes do.
    static func tickLabel(_ value: Double) -> String {
        FlowSyntax.formatNumber(value).replacingOccurrences(of: "-", with: "\u{2212}")
    }

    static func niceStep(span: Double, targetTicks: Int) -> Double {
        guard span.isFinite, span > 0, targetTicks > 0 else { return 1 }
        let rough = span / Double(targetTicks)
        let mag = pow(10, floor(log10(rough)))
        let norm = rough / mag
        let mult: Double
        if norm <= 1.5 { mult = 1 }
        else if norm <= 3.5 { mult = 2 }
        else if norm <= 7.5 { mult = 5 }
        else { mult = 10 }
        return mult * mag
    }

    /// `whole` says every value on the axis is a whole number, so the step is never below 1 and no tick shows a decimal.
    static func numberTicks(min lo: Double, max hi: Double, targetCount: Int = 6, whole: Bool = false) -> [LanesTick] {
        guard lo.isFinite, hi.isFinite, hi > lo else {
            return [LanesTick(value: lo, label: LanesAxisMath.tickLabel(lo))]
        }
        var step = niceStep(span: hi - lo, targetTicks: targetCount)
        if whole { step = max(step, 1) }
        guard step.isFinite, step > 0 else {
            return [LanesTick(value: lo, label: LanesAxisMath.tickLabel(lo)),
                    LanesTick(value: hi, label: LanesAxisMath.tickLabel(hi))]
        }
        let first = (lo / step).rounded(.up) * step
        var ticks: [LanesTick] = []
        var v = first
        var guardCount = 0
        while v <= hi + step * 1e-9 && guardCount < 40 {
            let clean = abs(v) < step * 1e-9 ? 0 : v
            ticks.append(LanesTick(value: clean, label: LanesAxisMath.tickLabel(clean)))
            v += step
            guardCount += 1
        }
        if ticks.isEmpty {
            ticks.append(LanesTick(value: lo, label: LanesAxisMath.tickLabel(lo)))
            ticks.append(LanesTick(value: hi, label: LanesAxisMath.tickLabel(hi)))
        }
        return ticks
    }

    /// Generates day, week, month, or year ticks for an ISO date span.
    static func dateTicks(min lo: Double, max hi: Double) -> [LanesTick] {
        let minDay = Int64(lo.rounded(.down))
        let maxDay = Int64(hi.rounded(.up))
        let span = max(1, maxDay - minDay)
        let loDate = LanesDate(days: minDay).civil()
        let hiDate = LanesDate(days: maxDay).civil()
        let multiYear = loDate.year != hiDate.year

        if span <= 12 {
            let stride: Int64 = span <= 7 ? 1 : 2
            return dayStepTicks(from: minDay, to: maxDay, stride: stride, includeYear: multiYear)
        }
        if span <= 60 {
            let stride: Int64 = span <= 30 ? 7 : 14
            return dayStepTicks(from: minDay, to: maxDay, stride: stride, includeYear: multiYear)
        }
        if span <= 120 {
            return dayStepTicks(from: minDay, to: maxDay, stride: 14, includeYear: multiYear)
        }
        if span <= 730 {
            let stepMonths = span <= 240 ? 1 : (span <= 420 ? 2 : 3)
            return monthTicks(from: loDate, to: maxDay, minDay: minDay, stepMonths: stepMonths, includeYear: multiYear)
        }
        let yearSpan = max(1, hiDate.year - loDate.year)
        let stepYears = yearSpan <= 6 ? 1 : (yearSpan <= 15 ? 2 : (yearSpan <= 40 ? 5 : 10))
        return yearTicks(fromYear: loDate.year, toDay: maxDay, minDay: minDay, stepYears: stepYears)
    }

    private static func dayStepTicks(from minDay: Int64, to maxDay: Int64, stride: Int64, includeYear: Bool) -> [LanesTick] {
        var out: [LanesTick] = []
        var d = minDay
        var lastYear: Int?
        var count = 0
        while d <= maxDay && count < 32 {
            let c = LanesDate(days: d).civil()
            let month = LanesDate.monthNames[max(0, min(11, c.month - 1))]
            let label: String
            if includeYear && (lastYear == nil || c.year != lastYear) {
                label = "\(month) \(c.day), \(c.year)"
            } else {
                label = "\(month) \(c.day)"
            }
            out.append(LanesTick(value: Double(d), label: label))
            lastYear = c.year
            d += stride
            count += 1
        }
        return out
    }

    private static func monthTicks(from lo: (year: Int, month: Int, day: Int), to maxDay: Int64, minDay: Int64,
                                   stepMonths: Int, includeYear: Bool) -> [LanesTick] {
        var year = lo.year
        var month = lo.month
        if lo.day > 1 {
            month += 1
            if month > 12 { month = 1; year += 1 }
        }
        var out: [LanesTick] = []
        var lastYear: Int?
        var count = 0
        while count < 36 {
            let d = LanesDate.from(year: year, month: month, day: 1).days
            if d > maxDay { break }
            if d >= minDay {
                let name = LanesDate.monthNames[max(0, min(11, month - 1))]
                let label = (includeYear && (lastYear == nil || year != lastYear)) ? "\(name) \(year)" : name
                out.append(LanesTick(value: Double(d), label: label))
                lastYear = year
            }
            month += stepMonths
            while month > 12 { month -= 12; year += 1 }
            count += 1
        }
        if out.isEmpty {
            return dayStepTicks(from: minDay, to: maxDay, stride: max(1, (maxDay - minDay) / 4), includeYear: includeYear)
        }
        return out
    }

    private static func yearTicks(fromYear: Int, toDay maxDay: Int64, minDay: Int64, stepYears: Int) -> [LanesTick] {
        var year = ((fromYear + stepYears - 1) / stepYears) * stepYears
        if year < 1 { year = 1 }
        var out: [LanesTick] = []
        var count = 0
        while year <= 9999 && count < 32 {
            let d = LanesDate.from(year: year, month: 1, day: 1).days
            if d > maxDay { break }
            if d >= minDay {
                out.append(LanesTick(value: Double(d), label: String(year)))
            }
            year += stepYears
            count += 1
        }
        if out.isEmpty {
            let c = LanesDate(days: minDay).civil()
            out.append(LanesTick(value: Double(minDay), label: String(c.year)))
        }
        return out
    }
}

/// Geometry utilities shared by `lanes` and `lanes git`.
enum LanesGeo {
    struct Box: Sendable, Equatable {
        var x0: Double
        var y0: Double
        var x1: Double
        var y1: Double

        var width: Double { x1 - x0 }
        var height: Double { y1 - y0 }
        var midX: Double { (x0 + x1) / 2 }
        var midY: Double { (y0 + y1) / 2 }

        func padded(_ d: Double) -> Box {
            Box(x0: x0 - d, y0: y0 - d, x1: x1 + d, y1: y1 + d)
        }

        func intersects(_ other: Box, pad: Double = 0) -> Bool {
            x0 - pad < other.x1 && x1 + pad > other.x0 && y0 - pad < other.y1 && y1 + pad > other.y0
        }

        func intersectsSegment(_ a: FlowPoint, _ b: FlowPoint) -> Bool {
            let loX = min(a.x, b.x), hiX = max(a.x, b.x)
            let loY = min(a.y, b.y), hiY = max(a.y, b.y)
            if hiX <= x0 || loX >= x1 || hiY <= y0 || loY >= y1 { return false }
            if a.x == b.x || a.y == b.y { return true }
            // Liang-Barsky clip test for diagonal segments.
            let dx = b.x - a.x, dy = b.y - a.y
            var t0 = 0.0, t1 = 1.0
            let checks: [(Double, Double)] = [(-dx, a.x - x0), (dx, x1 - a.x), (-dy, a.y - y0), (dy, y1 - a.y)]
            for (p, q) in checks {
                if abs(p) < 1e-12 {
                    if q < 0 { return false }
                } else {
                    let r = q / p
                    if p < 0 { t0 = max(t0, r) } else { t1 = min(t1, r) }
                    if t0 > t1 { return false }
                }
            }
            return true
        }
    }

    static func textBox(x: Double, y: Double, width: Double, size: Double, anchor: String) -> Box {
        let halfH = size * 0.56
        let left: Double
        switch anchor {
        case "middle": left = x - width / 2
        case "end": left = x - width
        default: left = x
        }
        return Box(x0: left, y0: y - halfH, x1: left + width, y1: y + halfH)
    }

    /// Cuts a vertical line at `x` from `y0` to `y1` around any blocking boxes so it never crosses text.
    static func verticalLinePath(x: Double, y0: Double, y1: Double, avoiding blockers: [Box], pad: Double = 2) -> String {
        guard y1 > y0 else { return "" }
        var cuts: [(Double, Double)] = []
        for b in blockers where x > b.x0 - pad && x < b.x1 + pad {
            let lo = max(y0, b.y0 - pad), hi = min(y1, b.y1 + pad)
            if hi > lo { cuts.append((lo, hi)) }
        }
        guard !cuts.isEmpty else {
            return "M\(FlowScene.n(x)),\(FlowScene.n(y0))V\(FlowScene.n(y1))"
        }
        cuts.sort { $0.0 < $1.0 }
        var merged: [(Double, Double)] = []
        for c in cuts {
            if let last = merged.last, c.0 <= last.1 {
                merged[merged.count - 1].1 = max(last.1, c.1)
            } else {
                merged.append(c)
            }
        }
        var d = ""
        var cursor = y0
        for (lo, hi) in merged {
            if lo - cursor > 1 {
                d += "M\(FlowScene.n(x)),\(FlowScene.n(cursor))V\(FlowScene.n(lo))"
            }
            cursor = max(cursor, hi)
        }
        if y1 - cursor > 1 {
            d += "M\(FlowScene.n(x)),\(FlowScene.n(cursor))V\(FlowScene.n(y1))"
        }
        return d
    }

    static func roundedRectPath(x: Double, y: Double, w: Double, h: Double, r: Double) -> String {
        let cr = max(0, min(r, w / 2, h / 2))
        if cr < 0.2 {
            return "M\(FlowScene.n(x)),\(FlowScene.n(y))H\(FlowScene.n(x + w))V\(FlowScene.n(y + h))H\(FlowScene.n(x))Z"
        }
        return "M\(FlowScene.n(x + cr)),\(FlowScene.n(y))H\(FlowScene.n(x + w - cr))"
            + "A\(FlowScene.n(cr)),\(FlowScene.n(cr)) 0 0 1 \(FlowScene.n(x + w)),\(FlowScene.n(y + cr))"
            + "V\(FlowScene.n(y + h - cr))"
            + "A\(FlowScene.n(cr)),\(FlowScene.n(cr)) 0 0 1 \(FlowScene.n(x + w - cr)),\(FlowScene.n(y + h))"
            + "H\(FlowScene.n(x + cr))"
            + "A\(FlowScene.n(cr)),\(FlowScene.n(cr)) 0 0 1 \(FlowScene.n(x)),\(FlowScene.n(y + h - cr))"
            + "V\(FlowScene.n(y + cr))"
            + "A\(FlowScene.n(cr)),\(FlowScene.n(cr)) 0 0 1 \(FlowScene.n(x + cr)),\(FlowScene.n(y))Z"
    }

    static func polylinePath(_ points: [FlowPoint]) -> String {
        guard let first = points.first else { return "" }
        var d = "M\(FlowScene.n(first.x)),\(FlowScene.n(first.y))"
        for p in points.dropFirst() {
            d += "L\(FlowScene.n(p.x)),\(FlowScene.n(p.y))"
        }
        return d
    }

    /// Ensures a horizontal span of tick labels fits without colliding.
    static func filterTicks(_ ticks: [LanesTick], xFor: (Double) -> Double, minGap: Double = 10) -> [LanesTick] {
        var kept: [LanesTick] = []
        var lastRight = -Double.infinity
        for tick in ticks {
            let x = xFor(tick.value)
            let w = FlowText.width(tick.label, size: 12, medium: false)
            let left = x - w / 2
            if left >= lastRight + minGap {
                kept.append(tick)
                lastRight = x + w / 2
            }
        }
        return kept
    }
}
