import Foundation

extension LanesLayout {
    static func appendSignals(
        _ model: LanesModel, placedSignals: [SignalGeometry], axis: Axis, geo: RowGeometry, states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for (i, sig) in model.signals.enumerated() {
            let yTop = geo.signalY[i]
            let yBot = yTop + signalHeight
            let yMid = (yTop + yBot) / 2
            let labelX = axis.left - labelGap

            marks.append(FlowScene.Mark(role: .title, layer: .front, x: labelX, y: yMid, anchor: "end"))
            for stepIdx in states.indices {
                let st = states[stepIdx].items[sig.itemIndex]
                stepMarks[stepIdx].append(FlowScene.MarkState(
                    on: sig.enter <= stepIdx && st.visible, dim: st.dim, d: "", text: st.label,
                    x: labelX, y: yMid, tone: st.tone?.rawValue, active: st.active
                ))
            }

            let built = placedSignals[i]
            // Bus fills.
            if !built.busFill.isEmpty {
                marks.append(FlowScene.Mark(role: .band, layer: .back))
                for stepIdx in states.indices {
                    let st = states[stepIdx].items[sig.itemIndex]
                    let tone = st.tone?.rawValue ?? "n3"
                    stepMarks[stepIdx].append(FlowScene.MarkState(
                        on: sig.enter <= stepIdx && st.visible, dim: st.dim, d: built.busFill, tone: tone, active: st.active
                    ))
                }
            }
            // Crisp waveform line (binary + bus edges).
            marks.append(FlowScene.Mark(role: .line, layer: .front))
            for stepIdx in states.indices {
                let st = states[stepIdx].items[sig.itemIndex]
                stepMarks[stepIdx].append(FlowScene.MarkState(
                    on: sig.enter <= stepIdx && st.visible, dim: st.dim, d: built.linePath, tone: st.tone?.rawValue, active: st.active
                ))
            }
            // Bus labels.
            for busLabel in built.labels {
                marks.append(FlowScene.Mark(role: .value, layer: .front, x: busLabel.x, y: busLabel.y, anchor: "middle"))
                for stepIdx in states.indices {
                    let st = states[stepIdx].items[sig.itemIndex]
                    stepMarks[stepIdx].append(FlowScene.MarkState(
                        on: sig.enter <= stepIdx && st.visible, dim: st.dim, d: "", text: busLabel.text,
                        x: busLabel.x, y: busLabel.y, tone: st.tone?.rawValue, active: st.active
                    ))
                }
            }
        }
    }
    struct SignalGeometry {
        var linePath: String
        var busFill: String
        var labels: [(x: Double, y: Double, width: Double, text: String)]
    }

    static func buildSignalGeometry(_ sig: LanesModel.Signal, yTop: Double, yBot: Double, axis: Axis,
                                            measure: (String, Double, Bool) -> Double) -> SignalGeometry {
        let yMid = (yTop + yBot) / 2
        let slant = min(4.0, (axis.x(for: 1) - axis.x(for: 0)) * 0.2)
        var lineD = ""
        var fillD = ""
        var labels: [(x: Double, y: Double, width: Double, text: String)] = []

        var i = 0
        var prevLevel: Double?
        while i < sig.values.count {
            let val = sig.values[i]
            let isBin = val == "0" || val == "1"
            let x0 = axis.x(for: Double(i))

            if isBin {
                let y = val == "1" ? yTop : yBot
                let x1 = axis.x(for: Double(i + 1))
                if let prev = prevLevel {
                    if abs(prev - y) > 0.1 {
                        lineD += "V\(FlowScene.n(y))"
                    }
                    lineD += "H\(FlowScene.n(x1))"
                } else {
                    lineD += "M\(FlowScene.n(x0)),\(FlowScene.n(y))H\(FlowScene.n(x1))"
                }
                prevLevel = y
                i += 1
            } else {
                // Merge consecutive identical bus values into one hexagonal segment.
                var j = i + 1
                while j < sig.values.count && sig.values[j] == val { j += 1 }
                let x1 = axis.x(for: Double(j))
                let s = min(slant, (x1 - x0) / 4)
                let hex = "M\(FlowScene.n(x0)),\(FlowScene.n(yMid))"
                    + "L\(FlowScene.n(x0 + s)),\(FlowScene.n(yTop))"
                    + "H\(FlowScene.n(x1 - s))"
                    + "L\(FlowScene.n(x1)),\(FlowScene.n(yMid))"
                    + "L\(FlowScene.n(x1 - s)),\(FlowScene.n(yBot))"
                    + "H\(FlowScene.n(x0 + s))Z"
                lineD += hex
                fillD += hex
                let labelW = measure(val, 12, false)
                if labelW + 8 <= (x1 - x0) {
                    labels.append(((x0 + x1) / 2, yMid, labelW, val))
                } else {
                    labels.append(((x0 + x1) / 2, yTop - 8, labelW, val))
                }
                prevLevel = nil
                i = j
            }
        }
        return SignalGeometry(linePath: lineD, busFill: fillD, labels: labels)
    }
}
