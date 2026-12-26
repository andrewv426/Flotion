import Foundation

/// One non-empty, comment-stripped line from Flow source, with its 1-indexed line number.
public struct FlowLine: Sendable, Equatable {
    public var number: Int
    public var raw: String
    public var text: String

    public init(number: Int, raw: String, text: String) {
        self.number = number
        self.raw = raw
        self.text = text
    }
}

/// The header and remaining body lines handed to a registered `FlowForm`.
public struct FlowBody: Sendable, Equatable {
    /// Registered form name, such as `"plot pie"` or `"sequence"`. Empty for ordinary `flow`.
    public var form: String
    /// Any text after the form header words on the first non-empty line, e.g. `"0..5"` for `plot radar 0..5`.
    public var args: String
    /// 1-indexed line number of the header line, or `0` when there is no header line.
    public var headerLine: Int
    /// Non-empty, comment-stripped lines after the header (or all lines when there is no header).
    public var lines: [FlowLine]

    public init(form: String, args: String = "", headerLine: Int = 0, lines: [FlowLine]) {
        self.form = form
        self.args = args
        self.headerLine = headerLine
        self.lines = lines
    }
}

/// Shared text parsing helpers for Flow and every form built on top of it.
public enum FlowSyntax {
    public static let maxNumber = 1e12
    public static let tones = FlowTone.allCases.map(\.rawValue) + ["none"]
    public static let toneAliases = [
        "green": "good", "success": "good", "ok": "good",
        "red": "bad", "error": "bad", "danger": "bad",
        "yellow": "warn", "orange": "warn", "warning": "warn",
        "blue": "accent", "highlight": "accent",
        "gray": "muted", "grey": "muted", "clear": "none",
    ]

    // MARK: Lines

    public static func lines(_ source: String) -> [FlowLine] {
        source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().compactMap { index, raw in
            let line = String(raw)
            let stripped = stripComment(line).trimmingCharacters(in: .whitespaces)
            guard !stripped.isEmpty else { return nil }
            return FlowLine(number: index + 1, raw: line, text: stripped)
        }
    }

    // MARK: Identifiers

    public static func isIDStart(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c == "_") }
    public static func isIDPart(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "-") }

    public static func isID(_ s: String) -> Bool {
        guard let first = s.first, isIDStart(first) else { return false }
        return s.allSatisfy(isIDPart)
    }

    public static func leadingWord(_ s: String) -> String {
        guard let first = s.first, isIDStart(first) else { return "" }
        return String(s.prefix(while: isIDPart))
    }

    // MARK: Comments, quotes, delimiters

    /// `#` starts a comment when it begins the line or follows a space, outside quotes.
    public static func stripComment(_ s: String) -> String {
        var quoted = false
        var previous: Character = " "
        for index in s.indices {
            let c = s[index]
            if c == "\"" { quoted.toggle() }
            else if c == "#", !quoted, previous.isWhitespace { return String(s[..<index]) }
            previous = c
        }
        return s
    }

    public static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.count >= 2 && t.hasPrefix("\"") && t.hasSuffix("\"") ? String(t.dropFirst().dropLast()) : t
    }

    /// Splits by `separator` outside quotes, `{...}` and `(...)`.
    public static func splitTopLevel(_ s: String, by separator: Character) -> [String] {
        var out: [String] = []
        var start = s.startIndex
        var braceDepth = 0
        var parenDepth = 0
        var quoted = false
        for index in s.indices {
            let c = s[index]
            if c == "\"" { quoted.toggle() }
            else if quoted { continue }
            else if c == "{" { braceDepth += 1 }
            else if c == "}", braceDepth > 0 { braceDepth -= 1 }
            else if c == "(" { parenDepth += 1 }
            else if c == ")", parenDepth > 0 { parenDepth -= 1 }
            else if c == separator, braceDepth == 0, parenDepth == 0 {
                out.append(String(s[start..<index]))
                start = s.index(after: index)
            }
        }
        out.append(String(s[start...]))
        return out
    }

    /// Splits at the first occurrence of `separator` outside quotes, `{...}` and `(...)`.
    public static func splitFirst(_ s: String, on separator: Character) -> (head: String, tail: String)? {
        split(s, on: separator, last: false)
    }

    /// Splits at the last occurrence. A label may contain the separator; a value never does.
    public static func splitLast(_ s: String, on separator: Character) -> (head: String, tail: String)? {
        split(s, on: separator, last: true)
    }

    private static func split(_ s: String, on separator: Character, last: Bool) -> (head: String, tail: String)? {
        var braceDepth = 0
        var parenDepth = 0
        var quoted = false
        var found: String.Index?
        for index in s.indices {
            let c = s[index]
            if c == "\"" { quoted.toggle() }
            else if quoted { continue }
            else if c == "{" { braceDepth += 1 }
            else if c == "}", braceDepth > 0 { braceDepth -= 1 }
            else if c == "(" { parenDepth += 1 }
            else if c == ")", parenDepth > 0 { parenDepth -= 1 }
            else if c == separator, braceDepth == 0, parenDepth == 0 {
                found = index
                if !last { break }
            }
        }
        guard let index = found else { return nil }
        return (s[..<index].trimmingCharacters(in: .whitespaces),
                s[s.index(after: index)...].trimmingCharacters(in: .whitespaces))
    }

    /// A trailing `{...}` that is not inside a quoted label.
    public static func attributeBlock(_ s: String) -> (rest: String, inner: String)? {
        guard s.hasSuffix("}"), let open = s.lastIndex(of: "{") else { return nil }
        let inner = s[s.index(after: open)..<s.index(before: s.endIndex)]
        guard !inner.contains("}"), s[..<open].filter({ $0 == "\"" }).count % 2 == 0 else { return nil }
        return (s[..<open].trimmingCharacters(in: .whitespaces), String(inner))
    }

    public static func parseAttributes(_ inner: String, line: Int, lowercaseValues: Bool = true)
        -> (attrs: [(key: String, value: String)], issues: [FlowIssue]) {
        var out: [(key: String, value: String)] = []
        var issues: [FlowIssue] = []
        for part in inner.split(whereSeparator: { $0 == "," || $0 == ";" }).map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
            let pieces = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pieces.count == 2, !pieces[0].isEmpty, pieces[0].allSatisfy(\.isLetter), !pieces[1].isEmpty {
                out.append((pieces[0].lowercased(), lowercaseValues ? pieces[1].lowercased() : pieces[1]))
            } else {
                issues.append(FlowIssue(line: line, message: "attributes are written `{key: value}`, got `\(part)`"))
            }
        }
        return (out, issues)
    }

    // MARK: Arrows

    public static func hasInvalidArrow(_ s: String) -> Bool {
        s.contains("-->") || s.contains("<--") || s.contains("-.->") || s.contains("<->")
    }

    public static func legacyEdgeHint(_ s: String) -> String? {
        if s.contains("<->") { return " Use `a -> b {type: bidirectional}` for a two-way edge." }
        if s.contains("<-") && !s.contains("<--") { return " Use `a -> b {type: backward}` for a backward edge." }
        if s.contains(" -- ") || s.hasSuffix(" --") { return " Use `a -> b {type: undirected}` for an undirected edge." }
        return nil
    }

    /// `a -> b -> c` where every segment is a valid id.
    public static func arrowChain(_ s: String) -> [String]? {
        guard s.contains("->"), !hasInvalidArrow(s) else { return nil }
        let ids = s.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
        guard ids.count >= 2, ids.allSatisfy(isID) else { return nil }
        return ids
    }

    /// `a -> b -> c, d, e` where all chain segments and comma-separated targets are valid ids.
    public static func arrowFanOut(_ s: String) -> (chain: [String], targets: [String])? {
        guard s.contains("->"), !hasInvalidArrow(s) else { return nil }
        let segments = s.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
        guard segments.count >= 2 else { return nil }
        let chain = Array(segments.dropLast())
        guard chain.allSatisfy(isID) else { return nil }
        let last = segments[segments.count - 1]
        let rawTargets = last.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !rawTargets.isEmpty, rawTargets.allSatisfy(isID) else { return nil }
        return (chain, rawTargets)
    }

    /// `a -> b` with both sides valid ids.
    public static func pair(_ s: String) -> (String, String)? {
        guard let ids = arrowChain(s), ids.count == 2 else { return nil }
        return (ids[0], ids[1])
    }

    // MARK: Numbers, ranges, lists

    public enum NumberResult: Sendable, Equatable {
        case value(Double)
        case invalid(String)
    }

    /// Parses a finite decimal number within `[-1e12, 1e12]`. Rejects NaN, infinity and oversized values.
    public static func parseNumber(_ raw: String) -> NumberResult {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return .invalid("expected a number") }
        let lower = t.lowercased()
        if lower == "nan" || lower == "+nan" || lower == "-nan" {
            return .invalid("number cannot be NaN")
        }
        if lower == "inf" || lower == "+inf" || lower == "-inf" || lower == "infinity" || lower == "+infinity" || lower == "-infinity" {
            return .invalid("number must be finite")
        }
        guard let value = Double(t), value.isFinite else {
            return .invalid("expected a number, got `\(t)`" + unitHint(t))
        }
        guard abs(value) <= maxNumber else {
            return .invalid("number `\(t)` is too large; keep values between -1e12 and 1e12")
        }
        return .value(value == 0 ? 0 : value)
    }

    /// `20%`, `12 ms` or `$5`: a number with its unit attached, which a form names once with `unit`.
    private static func unitHint(_ t: String) -> String {
        let digits = t.drop { currencySigns.contains(String($0)) }
        let number = digits.prefix { $0.isNumber || $0 == "." || $0 == "-" }
        let sign = String(t.prefix(t.count - digits.count))
        let unit = sign.isEmpty ? digits.dropFirst(number.count).trimmingCharacters(in: .whitespaces) : sign
        guard Double(number) != nil, !unit.isEmpty, unit.count <= 8, sign.isEmpty || digits.count == number.count,
              unit.allSatisfy({ $0.isLetter || $0 == "%" || $0 == "/" || currencySigns.contains(String($0)) }) else { return "" }
        return ". Write `\(number)`, and `unit \(unit)` on its own line"
    }

    /// Parses a numeric range `a..b` (both bounds finite and within `[-1e12, 1e12]`).
    public static func parseRange(_ raw: String) -> (range: (low: Double, high: Double)?, error: String?) {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard let split = t.range(of: "..") else {
            return (nil, "expected a range written `a..b`, got `\(t)`")
        }
        let left = String(t[..<split.lowerBound])
        let right = String(t[split.upperBound...])
        guard !right.contains("..") else {
            return (nil, "expected a range written `a..b`, got `\(t)`")
        }
        let low: Double
        switch parseNumber(left) {
        case .value(let v): low = v
        case .invalid(let msg): return (nil, msg)
        }
        let high: Double
        switch parseNumber(right) {
        case .value(let v): high = v
        case .invalid(let msg): return (nil, msg)
        }
        return ((low, high), nil)
    }

    /// Splits a comma-separated list outside quotes, `{...}` and `(...)`, trimming each entry.
    public static func parseList(_ raw: String, dropEmpty: Bool = true) -> [String] {
        let parts = splitTopLevel(raw, by: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return dropEmpty ? parts.filter { !$0.isEmpty } : parts
    }

    /// Parses a comma-separated list of finite numbers within `[-1e12, 1e12]`.
    public static func parseNumberList(_ raw: String, line: Int) -> (values: [Double], issues: [FlowIssue]) {
        let parts = parseList(raw, dropEmpty: false)
        var values: [Double] = []
        var issues: [FlowIssue] = []
        if parts.allSatisfy(\.isEmpty) {
            issues.append(FlowIssue(line: line, message: "expected a number"))
            return ([], issues)
        }
        for part in parts {
            switch parseNumber(part) {
            case .value(let v): values.append(v)
            case .invalid(let msg): issues.append(FlowIssue(line: line, message: msg))
            }
        }
        return (values, issues)
    }

    /// Formats a number concisely without trailing `.0` or `-0`.
    /// Below `0.01`, keeps about three significant digits (fixed decimal down to `1e-6`, scientific down to `1e-12`).
    public static func formatNumber(_ value: Double) -> String {
        guard value.isFinite, value != 0 else { return "0" }
        let magnitude = abs(value)
        if magnitude < 1e-12 { return "0" }
        if magnitude < 1e-6 {
            let parts = String(format: "%.2e", value).split(separator: "e")
            guard parts.count == 2, let exp = Int(parts[1]) else { return "0" }
            return "\(trimDecimalZeros(String(parts[0])))e\(exp)"
        }
        if magnitude < 0.01 {
            let decimals = max(0, 2 - Int(floor(log10(magnitude))))
            return trimDecimalZeros(String(format: "%.\(decimals)f", value))
        }
        let rounded = (value * 100).rounded() / 100
        if rounded == 0 { return "0" }
        if rounded == rounded.rounded(), abs(rounded) < 1e15 {
            return String(Int(rounded))
        }
        return trimDecimalZeros(String(format: "%.2f", rounded))
    }

    /// A value with its unit, as a reader sees it: a currency sign goes before the number (`$1500`),
    /// `%` follows with no space (`14%`), and other units follow after a space (`28 ms`).
    /// Negative values use the true minus sign (U+2212), as the axis ticks do.
    public static func formatValue(_ value: Double, unit: String?) -> String {
        let number = formatNumber(abs(value))
        let sign = value < 0 && number != "0" ? "\u{2212}" : ""
        guard let unit, !unit.isEmpty else { return sign + number }
        if currencySigns.contains(unit) { return sign + unit + number }
        if unit == "%" { return sign + number + "%" }
        return sign + number + " " + unit
    }

    private static let currencySigns: Set<String> = ["$", "\u{20AC}", "\u{00A3}", "\u{00A5}"]

    private static func trimDecimalZeros(_ s: String) -> String {
        var out = s
        while out.hasSuffix("0") { out.removeLast() }
        if out.hasSuffix(".") { out.removeLast() }
        return out
    }

    // MARK: Shared grammar helpers

    public static func parseTone(_ raw: String, line: Int) -> (tone: FlowTone?, valid: Bool, issue: FlowIssue?) {
        let name = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard tones.contains(name) else {
            let guess = toneAliases[name] ?? closest(name, in: tones)
            return (nil, false, FlowIssue(line: line, message: "tone must be one of \(tones.joined(separator: ", "))" + didYouMean(guess)))
        }
        return (FlowTone(rawValue: name), true, nil)
    }

    /// Parses `"Title": caption` or `Title: caption` after the `step` keyword.
    public static func parseStepHeader(_ rest: String, line: Int) -> (title: String, caption: String, issues: [FlowIssue]) {
        var title = rest, caption = ""
        var issues: [FlowIssue] = []
        if rest.hasPrefix("\""), let close = rest.dropFirst().firstIndex(of: "\"") {
            title = String(rest[rest.index(after: rest.startIndex)..<close])
            let after = rest[rest.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if after.hasPrefix(":") { caption = String(after.dropFirst()) }
            else if !after.isEmpty { issues.append(FlowIssue(line: line, message: "a step is written `step \"Title\": caption`")) }
        } else if let split = rest.range(of: ": ") {
            title = String(rest[..<split.lowerBound])
            caption = String(rest[split.upperBound...])
        } else if rest.hasSuffix(":") {
            title = String(rest.dropLast())
        }
        title = title.trimmingCharacters(in: .whitespaces)
        if title.isEmpty { issues.append(FlowIssue(line: line, message: "a step needs a title: `step \"Title\": caption`")) }
        return (title, caption.trimmingCharacters(in: .whitespaces), issues)
    }

    /// Parses `group id "Title" {`, returning the id and title (defaults to id when omitted).
    public static func parseGroupHeader(_ rest: String, line: Int) -> (id: String, title: String, issue: FlowIssue?) {
        let help = "write a group as `group id \"Title\" {` and close it with `}` on its own line"
        guard rest.hasSuffix("{") else { return ("", "", FlowIssue(line: line, message: help)) }
        let body = rest.dropLast().trimmingCharacters(in: .whitespaces)
        let id = leadingWord(body)
        guard !id.isEmpty else { return ("", "", FlowIssue(line: line, message: help)) }
        var title = body.dropFirst(id.count).trimmingCharacters(in: .whitespaces)
        if title.hasPrefix(":") { title = title.dropFirst().trimmingCharacters(in: .whitespaces) }
        let unquoted = unquote(title)
        return (id, unquoted.isEmpty ? id : unquoted, nil)
    }

    // MARK: Unknown verbs

    private static let verbAliases = [
        "highlight": "mark", "color": "mark", "colour": "mark", "emphasize": "focus", "dim": "focus", "select": "focus",
        "label": "tag", "annotate": "tag", "status": "tag", "remove": "hide", "delete": "hide", "add": "show", "reveal": "show",
        "update": "set", "change": "set", "rename": "set",
    ]

    /// What to say about a line in a step that starts like a command no form has, such as `highlight a`.
    static func unknownVerb(_ statement: String, verbs: [String]) -> String? {
        let word = leadingWord(statement)
        let rest = statement.dropFirst(word.count)
        guard !word.isEmpty, rest.first?.isWhitespace == true, !["-", "<", "=", ":", "["].contains(rest.trimmingCharacters(in: .whitespaces).prefix(1)) else { return nil }
        let guess = verbAliases[word.lowercased()].flatMap { verbs.contains($0) ? $0 : nil } ?? closest(word, in: verbs)
        return "`\(word)` is not something a step can do. Steps use \(verbs.map { "`\($0)`" }.joined(separator: ", "))" + didYouMean(guess)
    }

    // MARK: Closest match

    public static func didYouMean(_ guess: String?) -> String {
        guess.map { ", did you mean `\($0)`?" } ?? ""
    }

    /// The option within two edits of `word`, if there is one. Short words get less leeway, and one- or
    /// two-letter words none: every other short id is "close" to them, which would only mislead.
    public static func closest(_ word: String, in options: [String]) -> String? {
        guard word.prefix(65).count <= 64 else { return nil }
        let a = Array(word.lowercased())
        var best: String?
        var bestDistance = a.count <= 2 ? 1 : a.count <= 4 ? 2 : 3
        for option in options.sorted() {
            let b = Array(option.lowercased())
            var row = Array(0...b.count)
            for i in 0..<a.count {
                var previous = row[0]
                row[0] = i + 1
                for j in 0..<b.count {
                    let current = row[j + 1]
                    row[j + 1] = min(row[j + 1] + 1, row[j] + 1, previous + (a[i] == b[j] ? 0 : 1))
                    previous = current
                }
            }
            if row[b.count] < bestDistance { bestDistance = row[b.count]; best = option }
        }
        return best
    }
}
