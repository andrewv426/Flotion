import Foundation

/// Text measuring, wrapping and rectangle helpers shared by the sets layout.
extension SetsLayout {
    /// Caches text widths so each label is measured once per layout.
    struct Measurer {
        struct Key: Hashable {
            var text: String
            var size: Double
            var medium: Bool
        }

        var cache: [Key: Double] = [:]

        mutating func width(_ text: String, size: Double, medium: Bool) -> Double {
            let key = Key(text: text, size: size, medium: medium)
            if let hit = cache[key] { return hit }
            let w = FlowText.width(text, size: size, medium: medium)
            cache[key] = w
            return w
        }
    }

    /// Splits text into lines no wider than `maxWidth`. A single word too wide is broken by character.
    static func wrapText(
        _ text: String,
        maxWidth: Double,
        size: Double,
        medium: Bool,
        measurer: inout Measurer
    ) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        if measurer.width(trimmed, size: size, medium: medium) <= maxWidth {
            return [trimmed]
        }

        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        var lines: [String] = []
        var current = ""

        for word in words {
            let candidate = current.isEmpty ? word : "\(current) \(word)"
            if measurer.width(candidate, size: size, medium: medium) <= maxWidth {
                current = candidate
            } else if !current.isEmpty {
                lines.append(current)
                current = word
            } else {
                var chunk = ""
                for ch in word {
                    let next = chunk + String(ch)
                    if !chunk.isEmpty && measurer.width(next, size: size, medium: medium) > maxWidth {
                        lines.append(chunk)
                        chunk = String(ch)
                    } else {
                        chunk = next
                    }
                }
                current = chunk
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    static func unionRect(_ base: FlowRect, _ boxes: [TextBox]) -> FlowRect {
        var minX = base.x, maxX = base.x + base.w
        var minY = base.y, maxY = base.y + base.h
        for b in boxes {
            minX = min(minX, b.x)
            maxX = max(maxX, b.right)
            minY = min(minY, b.y)
            maxY = max(maxY, b.bottom)
        }
        return FlowRect(x: minX, y: minY, w: maxX - minX, h: maxY - minY)
    }

    static func polyline(_ pts: [FlowPoint]) -> String {
        pts.enumerated().map { idx, p in
            "\(idx == 0 ? "M" : "L")\(FlowScene.n(p.x)),\(FlowScene.n(p.y))"
        }.joined()
    }

    /// Liang-Barsky test: does the segment touch the box?
    static func segmentIntersectsRect(_ a: FlowPoint, _ b: FlowPoint, _ r: TextBox) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        var t0 = 0.0, t1 = 1.0
        let p = [-dx, dx, -dy, dy]
        let q = [a.x - r.x, r.right - a.x, a.y - r.y, r.bottom - a.y]
        for i in 0..<4 {
            if abs(p[i]) < 1e-12 {
                if q[i] < 0 { return false }
            } else {
                let t = q[i] / p[i]
                if p[i] < 0 {
                    if t > t1 { return false }
                    if t > t0 { t0 = t }
                } else {
                    if t < t0 { return false }
                    if t < t1 { t1 = t }
                }
            }
        }
        return t0 <= t1
    }
}
