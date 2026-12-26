import Foundation

/// Lays out a `SetsModel` into a `FlowScene`. The steps live in four files:
/// - `SetsLayoutContext.swift`: the placement pipeline (set names, contents inside, outside, composite)
/// - `SetsLayoutPlacement.swift`: where one label or content block goes
/// - `SetsLayoutLeaders.swift`: leader routes that avoid text and cross few circles
/// - `SetsLayoutMarks.swift`: the fixed mark list and the mark states for every step
enum SetsLayout {
    static let setFontSize = 14.0
    static let contentFontSize = 14.0
    static let smallFontSize = 12.0
    static let lineHeight14 = 17.0
    static let lineHeight12 = 15.0
    static let boxPad = 18.0
    static let boxTopBand = 24.0
    static let outerMargin = 16.0
    static let maxLabelWidth = 140.0
    static let maxLines = 4
    static let textClearance = 3.0
    static let edgePad = 3.0

    static let allTones = ["accent", "good", "warn", "bad", "muted"]

    struct TextBox {
        var x: Double // left
        var y: Double // top
        var w: Double
        var h: Double

        var centerX: Double { x + w / 2 }
        var centerY: Double { y + h / 2 }
        var right: Double { x + w }
        var bottom: Double { y + h }

        func padded(_ p: Double) -> TextBox {
            TextBox(x: x - p, y: y - p, w: w + p * 2, h: h + p * 2)
        }

        func union(_ o: TextBox) -> TextBox {
            let minX = min(x, o.x), minY = min(y, o.y)
            return TextBox(x: minX, y: minY, w: max(right, o.right) - minX, h: max(bottom, o.bottom) - minY)
        }

        func contains(_ p: FlowPoint) -> Bool {
            p.x >= x && p.x <= right && p.y >= y && p.y <= bottom
        }

        func intersects(_ other: TextBox, pad: Double = 0) -> Bool {
            x - pad < other.right && right + pad > other.x &&
            y - pad < other.bottom && bottom + pad > other.y
        }

        /// Segments along one side: at least 1, at most 512, and never a trap from a non-finite size.
        static func sampleCount(_ segments: Double) -> Int {
            guard segments.isFinite else { return 1 }
            return min(512, max(1, Int(ceil(segments))))
        }

        /// The middle and points along the outline, used to test that a box stays inside or outside a circle.
        func perimeterSamples(step: Double = 4.0) -> [FlowPoint] {
            var pts: [FlowPoint] = [FlowPoint(x: centerX, y: centerY)]
            let nx = TextBox.sampleCount(w / step)
            let ny = TextBox.sampleCount(h / step)
            for i in 0...nx {
                let px = x + w * Double(i) / Double(nx)
                pts.append(FlowPoint(x: px, y: y))
                pts.append(FlowPoint(x: px, y: bottom))
            }
            for j in 1..<ny {
                let py = y + h * Double(j) / Double(ny)
                pts.append(FlowPoint(x: x, y: py))
                pts.append(FlowPoint(x: right, y: py))
            }
            return pts
        }
    }

    struct PlacedBlock {
        var lines: [String]
        var fontSize: Double // 14 (.title) or 12 (.value/.note)
        var anchor: String   // "start", "middle", "end"
        var anchorX: Double
        var topY: Double
        var box: TextBox
        var leaderTarget: FlowPoint?
    }

    struct ContentPlacement {
        var block: PlacedBlock
        var tagBlock: PlacedBlock?
    }

    struct SetPlacement {
        var setIndex: Int
        var block: PlacedBlock
        var tagBlock: PlacedBlock?
    }

    /// Mark indices for one labelled block: its text lines, its tag lines and optional leaders.
    struct BlockMarkRefs {
        var lineIndices: [Int]
        var tagLineIndices: [Int]
        var leaderIndex: Int?
        var dotIndex: Int?
        var tagLeaderIndex: Int?
        var tagDotIndex: Int?
    }

    /// Identifies one region leader: the value of a region (`isTag` false) or its tag.
    struct LeaderSlot: Hashable {
        var regionIndex: Int
        var isTag: Bool
    }

    struct LeaderRoute {
        var path: String
        var target: FlowPoint
    }

    /// The viewBox, the universe box and where its name goes.
    struct Frame {
        var boxRect: FlowRect?
        var universeTextPos: FlowPoint?
        var viewX: Double
        var viewY: Double
        var viewW: Double
        var viewH: Double
    }

    /// The fixed mark list and the indices each part of the figure writes to.
    struct MarkRefs {
        var marks: [FlowScene.Mark]
        var boxFrameIndex: Int?
        var universeLabelIndex: Int?
        var circleFrameStart: Int
        var setRefs: [Int: BlockMarkRefs]
        var regionRefs: [Int: BlockMarkRefs]
    }

    /// Circle sizes to try, smallest first, as multiples of the drawn size.
    static let circleScales = [1.0, 1.25, 1.45, 1.7]
    /// The widest figure, in points, so it fits the 708 pt column without shrinking its text.
    static let maxFigureWidth = 708.0

    static func layout(_ model: SetsModel) -> FlowScene {
        var ctx = placeAtBestScale(model)
        let frame = ctx.frame()
        let refs = ctx.allocateMarks(showBox: frame.boxRect != nil)
        let leaders = (sets: ctx.setPaths, regions: ctx.regionRoutes)
        let steps = ctx.stepStates(refs: refs, leaders: leaders, frame: frame)

        let titleWidth = model.doc.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0
        return FlowScene(
            x: frame.viewX, y: frame.viewY, w: frame.viewW, h: frame.viewH,
            stepped: !model.doc.steps.isEmpty,
            titleWidth: titleWidth,
            marks: refs.marks,
            steps: steps
        )
    }

    /// The smallest circle size at which every region's contents fit inside and the figure stays within
    /// `maxFigureWidth`. When no size does, the one with the fewest texts outside, the smaller one on a tie.
    /// One size serves every step, because the placement uses the longest text over all steps.
    static func placeAtBestScale(_ model: SetsModel) -> Context {
        var best: Context?
        var bestScore = (Int.max, Int.max)
        for scale in circleScales {
            var ctx = Context(model: model.scaled(by: scale))
            ctx.placeAll(routing: false)
            let score = (ctx.frame().viewW > maxFigureWidth ? 1 : 0, ctx.outsideAtomicCount)
            if score < bestScore {
                best = ctx
                bestScore = score
            }
            if score == (0, 0) { break }
        }
        // Route the chosen size's leaders. Only when one has no clear route does it place again, with that text in notes.
        var chosen = best ?? Context(model: model)
        if chosen.routeLeaders().isEmpty { return chosen }
        chosen.placeAll()
        return chosen
    }
}

extension SetsModel {
    /// The same figure with every circle scaled about the origin.
    func scaled(by s: Double) -> SetsModel {
        var out = self
        out.circles = circles.map { SetsCircle(cx: $0.cx * s, cy: $0.cy * s, r: $0.r * s) }
        return out
    }
}
