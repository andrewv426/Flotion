import Foundation

/// A diagram form keyed by its first line, such as `"plot pie"`, `"sequence"` or `"cells"`.
/// Adding a form means adding its source file and appending one value to `FlowForms.all`.
public struct FlowForm: Sendable {
    /// First-line keyword(s), lowercase, e.g. `"plot pie"`.
    public var name: String
    /// One short line explaining when to choose this form, shown to the model.
    public var use: String
    /// Shortest valid snippet (one or a few lines) for the compact MCP table.
    public var example: String
    /// Full syntax of this form with one complete example, appended when a call fails for this form.
    public var guide: String
    /// Builds a resolved scene from the lines after the header, or reports every issue by line.
    public var scene: @Sendable (FlowBody) -> (scene: FlowScene?, issues: [FlowIssue])
    /// Optional form-specific counts included in the MCP tool result, e.g. `["slices": 4]`.
    public var summary: (@Sendable (FlowScene) -> [String: Int])?

    public init(
        name: String,
        use: String,
        example: String,
        guide: String,
        scene: @escaping @Sendable (FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]),
        summary: (@Sendable (FlowScene) -> [String: Int])? = nil
    ) {
        self.name = name
        self.use = use
        self.example = example
        self.guide = guide
        self.scene = scene
        self.summary = summary
    }
}

/// Registry of every Flow form beyond ordinary `flow right | down`.
public enum FlowForms {
    public static let all: [FlowForm] = [
        sequenceForm,
        plotForm,
        plotBarsForm,
        plotRadarForm,
        plotQuadrantForm,
        plotPieForm,
        cellsForm,
        cellsTreemapForm,
        lanesForm,
        lanesGitForm,
        flowMindForm,
        flowSankeyForm,
        setsForm,
    ]

    /// The family words that claim the first line when followed by a subform (even an unknown one).
    private static var familyWords: Set<String> {
        var words = Set<String>()
        for form in all {
            if let first = form.name.split(separator: " ").first {
                words.insert(String(first))
            }
        }
        words.remove("flow")
        return words
    }

    public enum HeaderMatch: Sendable {
        /// Ordinary `flow right | down` (or source with no registered header).
        case flow
        /// A registered form matched the first non-empty line.
        case form(FlowForm, FlowBody)
        /// A known family word appeared with an unknown form name.
        case unknown(header: String, line: Int, issue: FlowIssue)
    }

    /// Inspects the first non-empty line and routes to a registered form, ordinary `flow`, or an error.
    public static func match(_ source: String) -> HeaderMatch {
        let allLines = FlowSyntax.lines(source)
        guard let first = allLines.first else { return .flow }
        let words = first.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let rawFirst = words.first else { return .flow }
        let w1 = rawFirst.lowercased()
        let afterW1 = first.text.dropFirst(rawFirst.count).trimmingCharacters(in: .whitespaces)
        // A node or edge declaration like `sequence: Sequence` or `plot -> api` stays ordinary flow.
        if afterW1.hasPrefix(":") || afterW1.hasPrefix("->") { return .flow }

        if words.count >= 2 {
            let twoWord = "\(w1) \(words[1].lowercased())"
            if let form = all.first(where: { $0.name == twoWord }) {
                let tail = dropWords(first.text, count: 2)
                return .form(form, FlowBody(form: form.name, args: tail, headerLine: first.number, lines: Array(allLines.dropFirst())))
            }
        }
        if w1 != "flow", let form = all.first(where: { $0.name == w1 }) {
            // Avoid swallowing unknown subforms (like `plot pei`) when a family has multi-word forms.
            let hasSubforms = all.contains { $0.name.hasPrefix(w1 + " ") }
            if words.count == 1 || !hasSubforms {
                let tail = dropWords(first.text, count: 1)
                return .form(form, FlowBody(form: form.name, args: tail, headerLine: first.number, lines: Array(allLines.dropFirst())))
            }
        }
        if familyWords.contains(w1) {
            let header = words.count >= 2 ? "\(rawFirst) \(words[1])" : rawFirst
            let options = ["flow right", "flow down"] + all.map(\.name)
            let guess = FlowSyntax.closest(header, in: options)
            let issue = FlowIssue(
                line: first.number,
                message: "unknown form `\(header)`. Available forms: \(options.joined(separator: ", "))" + FlowSyntax.didYouMean(guess)
            )
            return .unknown(header: header, line: first.number, issue: issue)
        }
        if let intended = commonNames[w1.filter(\.isLetter)], !namesANode(rawFirst, words: words, in: allLines.dropFirst()) {
            let direction = w1 == "graph" || w1 == "flowchart" ? words.dropFirst().first.map { $0.lowercased().hasPrefix("l") ? "flow right" : "flow down" } : nil
            let issue = FlowIssue(line: first.number, message: "unknown form `\(first.text)`" + FlowSyntax.didYouMean(direction ?? intended))
            return .unknown(header: first.text, line: first.number, issue: issue)
        }
        return .flow
    }

    /// Names other tools use for a figure, and the form that draws it.
    private static let commonNames = [
        "pie": "plot pie", "piechart": "plot pie", "bar": "plot bars", "bars": "plot bars", "barchart": "plot bars", "histogram": "plot bars",
        "chart": "plot", "radar": "plot radar", "spider": "plot radar", "quadrant": "plot quadrant", "quadrantchart": "plot quadrant",
        "treemap": "cells treemap", "array": "cells", "gantt": "lanes", "timeline": "lanes", "waveform": "lanes",
        "git": "lanes git", "gitgraph": "lanes git", "mind": "flow mind", "mindmap": "flow mind", "tree": "flow mind",
        "sankey": "flow sankey", "venn": "sets", "euler": "sets", "sequencediagram": "sequence", "graph": "flow right", "flowchart": "flow right",
    ]

    /// Whether the first line really starts a plain graph, as `tree` or `tree {shape: pill}` does when an arrow uses `tree`.
    private static func namesANode(_ word: String, words: [String], in lines: ArraySlice<FlowLine>) -> Bool {
        if words.count > 1, words[1].hasPrefix("{") { return true }
        return lines.contains { line in line.text.split { !FlowSyntax.isIDPart($0) }.contains { $0 == word } }
    }

    /// Returns the registered form matching the source's first line, or `nil` for ordinary `flow` / unknown headers.
    public static func form(for source: String) -> FlowForm? {
        if case .form(let form, _) = match(source) { return form }
        return nil
    }

    /// Parses and resolves any Flow source (registered form or ordinary `flow`).
    public static func parse(_ source: String) -> (scene: FlowScene?, form: FlowForm?, issues: [FlowIssue]) {
        switch match(source) {
        case .flow:
            let (diagram, issues) = FlowParser.parse(source)
            guard issues.isEmpty else { return (nil, nil, issues) }
            return (FlowScene(diagram: diagram), nil, [])
        case .form(let form, let body):
            let result = form.scene(body)
            return (result.scene, form, result.issues)
        case .unknown(_, _, let issue):
            return (nil, nil, [issue])
        }
    }

    /// Validates any Flow source and returns every issue by line.
    public static func validate(_ source: String) -> [FlowIssue] {
        parse(source).issues
    }

    /// Compact table of registered forms for the MCP tool description.
    public static var guideTable: String {
        guard !all.isEmpty else { return "" }
        let rows = all.map { form in
            "- `\(form.name)` — \(form.use). Example: `\(form.example)`"
        }.joined(separator: "\n")
        return """
            Other forms (write on the first line; full syntax is returned if a call fails):
            \(rows)
            """
    }

    private static func dropWords(_ text: String, count: Int) -> String {
        var remaining = text[...]
        for _ in 0..<count {
            remaining = remaining.drop(while: \.isWhitespace)
            remaining = remaining.drop(while: { !$0.isWhitespace })
        }
        return remaining.trimmingCharacters(in: .whitespaces)
    }
}
