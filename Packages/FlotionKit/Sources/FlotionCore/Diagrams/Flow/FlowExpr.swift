import Foundation

/// A small, bounded recursive-descent parser and evaluator for mathematical expressions in `plot`.
/// Supports numbers, `x`, `pi`, `e`, `+ - * / ^`, parentheses, unary minus (looser than `^`),
/// and a closed list of math functions. Disallows implicit multiplication.
public struct FlowExpr: Sendable, Equatable {
    public static let maxLength = 300
    public static let maxDepth = 32

    public static let unaryFunctions: Set<String> = [
        "exp", "ln", "log2", "sqrt", "abs", "sin", "cos", "tan", "floor", "fact",
    ]
    public static let binaryFunctions: Set<String> = ["min", "max"]
    public static let ternaryFunctions: Set<String> = ["normal"]
    public static let allFunctions: Set<String> = unaryFunctions.union(binaryFunctions).union(ternaryFunctions)

    public let source: String
    private let nodes: [Node]
    private let root: Int

    private enum Node: Sendable, Equatable {
        case number(Double)
        case variable
        case negate(Int)
        case add(Int, Int)
        case sub(Int, Int)
        case mul(Int, Int)
        case div(Int, Int)
        case pow(Int, Int)
        case call1(String, Int)
        case call2(String, Int, Int)
        case call3(String, Int, Int, Int)
    }

    public static func parse(_ raw: String, line: Int) -> (expr: FlowExpr?, issue: FlowIssue?) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return (nil, FlowIssue(line: line, message: "expected an expression after `=`"))
        }
        guard trimmed.count <= maxLength else {
            return (nil, FlowIssue(line: line, message: "expression is too long (\(trimmed.count) characters; max \(maxLength))"))
        }

        let lexed = tokenize(trimmed, line: line)
        if let issue = lexed.issue { return (nil, issue) }
        guard !lexed.tokens.isEmpty else {
            return (nil, FlowIssue(line: line, message: "expected an expression after `=`"))
        }

        var parser = Parser(tokens: lexed.tokens, line: line)
        let root = parser.parseExpression(depth: 0)
        if let issue = parser.issue { return (nil, issue) }
        guard let root else {
            return (nil, FlowIssue(line: line, message: "cannot read expression `\(trimmed)`"))
        }
        if let extra = parser.current {
            if case .rightParen = extra.kind {
                return (nil, FlowIssue(line: line, message: "unexpected `)` in expression"))
            }
            if case .comma = extra.kind {
                return (nil, FlowIssue(line: line, message: "unexpected `,` in expression"))
            }
            return (nil, FlowIssue(line: line, message: "unexpected `\(extra.text)` in expression"))
        }
        return (FlowExpr(source: trimmed, nodes: parser.nodes, root: root), nil)
    }

    /// Evaluates the expression at `x`. Returns `.nan` or a non-finite value on domain errors
    /// (such as division by zero, `ln` of a non-positive number, or `sqrt` of a negative).
    public func evaluate(x: Double) -> Double {
        evalNode(root, x: x)
    }

    private func evalNode(_ index: Int, x: Double) -> Double {
        switch nodes[index] {
        case .number(let v): return v
        case .variable: return x
        case .negate(let a): return -evalNode(a, x: x)
        case .add(let a, let b): return evalNode(a, x: x) + evalNode(b, x: x)
        case .sub(let a, let b): return evalNode(a, x: x) - evalNode(b, x: x)
        case .mul(let a, let b): return evalNode(a, x: x) * evalNode(b, x: x)
        case .div(let a, let b):
            let denom = evalNode(b, x: x)
            if denom == 0 { return .nan }
            return evalNode(a, x: x) / denom
        case .pow(let a, let b):
            return Foundation.pow(evalNode(a, x: x), evalNode(b, x: x))
        case .call1(let name, let a):
            let v = evalNode(a, x: x)
            guard v.isFinite else { return .nan }
            switch name {
            case "exp": return Foundation.exp(v)
            case "ln": return v > 0 ? Foundation.log(v) : .nan
            case "log2": return v > 0 ? Foundation.log2(v) : .nan
            case "sqrt": return v >= 0 ? v.squareRoot() : .nan
            case "abs": return abs(v)
            case "sin": return Foundation.sin(v)
            case "cos": return Foundation.cos(v)
            case "tan": return Foundation.tan(v)
            case "floor": return v.rounded(.down)
            case "fact": return factorial(v)
            default: return .nan
            }
        case .call2(let name, let a, let b):
            let va = evalNode(a, x: x)
            let vb = evalNode(b, x: x)
            guard va.isFinite && vb.isFinite else { return .nan }
            switch name {
            case "min": return min(va, vb)
            case "max": return max(va, vb)
            default: return .nan
            }
        case .call3(let name, let a, let b, let c):
            let vx = evalNode(a, x: x)
            let mu = evalNode(b, x: x)
            let sd = evalNode(c, x: x)
            guard vx.isFinite && mu.isFinite && sd.isFinite && sd > 0 else { return .nan }
            switch name {
            case "normal":
                let z = (vx - mu) / sd
                return Foundation.exp(-0.5 * z * z) / (sd * (2 * Double.pi).squareRoot())
            default:
                return .nan
            }
        }
    }

    private func factorial(_ v: Double) -> Double {
        if v < 0 {
            if abs(v - v.rounded()) < 1e-12 { return .nan }
            return tgamma(v + 1)
        }
        if v > 170 { return .infinity }
        if abs(v - v.rounded()) < 1e-12 {
            let n = Int(v.rounded())
            var acc = 1.0
            if n >= 2 {
                for i in 2...n { acc *= Double(i) }
            }
            return acc
        }
        return tgamma(v + 1)
    }

    // MARK: Tokenizer

    private enum TokenKind: Equatable {
        case number(Double)
        case ident(String)
        case plus, minus, star, slash, caret
        case leftParen, rightParen, comma
    }

    private struct Token {
        var kind: TokenKind
        var text: String
    }

    private static func tokenize(_ source: String, line: Int) -> (tokens: [Token], issue: FlowIssue?) {
        let chars = Array(source)
        var i = 0
        var out: [Token] = []

        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }

            if c.isASCII && (c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber)) {
                let start = i
                var hasDot = false
                while i < chars.count && (chars[i].isNumber || (!hasDot && chars[i] == ".")) {
                    if chars[i] == "." { hasDot = true }
                    i += 1
                }
                // Scientific notation only when `e`/`E` is followed by digits or `+/-` digits.
                if i < chars.count && (chars[i] == "e" || chars[i] == "E") {
                    var j = i + 1
                    if j < chars.count && (chars[j] == "+" || chars[j] == "-") { j += 1 }
                    if j < chars.count && chars[j].isNumber {
                        i = j
                        while i < chars.count && chars[i].isNumber { i += 1 }
                    }
                }
                let text = String(chars[start..<i])
                guard let value = Double(text), value.isFinite else {
                    return ([], FlowIssue(line: line, message: "invalid number `\(text)` in expression"))
                }
                guard abs(value) <= FlowSyntax.maxNumber else {
                    return ([], FlowIssue(line: line, message: "number `\(text)` is too large; keep values between -1e12 and 1e12"))
                }
                out.append(Token(kind: .number(value), text: text))
                // Catch implicit multiplication like `2x`, `2pi`, `2(x+1)` right away.
                if i < chars.count {
                    let next = chars[i]
                    if next.isASCII && (next.isLetter || next == "_") {
                        var end = i
                        while end < chars.count && chars[end].isASCII && (chars[end].isLetter || chars[end].isNumber || chars[end] == "_") {
                            end += 1
                        }
                        let rhs = String(chars[i..<end])
                        return ([], FlowIssue(line: line, message: "no implicit multiplication; write `\(text)*\(rhs)` instead of `\(text)\(rhs)`"))
                    }
                    if next == "(" {
                        return ([], FlowIssue(line: line, message: "no implicit multiplication; write `\(text)*(...)` instead of `\(text)(...)`"))
                    }
                }
                continue
            }

            if c.isASCII && (c.isLetter || c == "_") {
                let start = i
                while i < chars.count && chars[i].isASCII && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    i += 1
                }
                let text = String(chars[start..<i])
                out.append(Token(kind: .ident(text), text: text))
                continue
            }

            switch c {
            case "+": out.append(Token(kind: .plus, text: "+"))
            case "-": out.append(Token(kind: .minus, text: "-"))
            case "*": out.append(Token(kind: .star, text: "*"))
            case "/": out.append(Token(kind: .slash, text: "/"))
            case "^": out.append(Token(kind: .caret, text: "^"))
            case "(": out.append(Token(kind: .leftParen, text: "("))
            case ")":
                out.append(Token(kind: .rightParen, text: ")"))
                if i + 1 < chars.count {
                    let next = chars[i + 1]
                    if next == "(" || (next.isASCII && (next.isLetter || next.isNumber || next == "_")) {
                        return ([], FlowIssue(line: line, message: "no implicit multiplication; add `*` after `)`"))
                    }
                }
            case ",": out.append(Token(kind: .comma, text: ","))
            default:
                return ([], FlowIssue(line: line, message: "unexpected character `\(c)` in expression"))
            }
            i += 1
        }
        return (out, nil)
    }

    // MARK: Recursive-descent parser

    private struct Parser {
        let tokens: [Token]
        let line: Int
        var pos: Int = 0
        var nodes: [Node] = []
        var issue: FlowIssue?

        var current: Token? { pos < tokens.count ? tokens[pos] : nil }

        mutating func push(_ node: Node) -> Int {
            let idx = nodes.count
            nodes.append(node)
            return idx
        }

        mutating func fail(_ message: String) {
            if issue == nil { issue = FlowIssue(line: line, message: message) }
        }

        mutating func checkDepth(_ depth: Int) -> Bool {
            if depth > FlowExpr.maxDepth {
                fail("expression is nested too deeply (max depth \(FlowExpr.maxDepth))")
                return false
            }
            return true
        }

        mutating func parseExpression(depth: Int) -> Int? {
            guard checkDepth(depth), var left = parseTerm(depth: depth + 1) else { return nil }
            while let tok = current {
                switch tok.kind {
                case .plus:
                    pos += 1
                    guard let right = parseTerm(depth: depth + 1) else { return nil }
                    left = push(.add(left, right))
                case .minus:
                    pos += 1
                    guard let right = parseTerm(depth: depth + 1) else { return nil }
                    left = push(.sub(left, right))
                default:
                    return left
                }
            }
            return left
        }

        mutating func parseTerm(depth: Int) -> Int? {
            guard checkDepth(depth), var left = parseUnary(depth: depth + 1) else { return nil }
            while let tok = current {
                switch tok.kind {
                case .star:
                    pos += 1
                    guard let right = parseUnary(depth: depth + 1) else { return nil }
                    left = push(.mul(left, right))
                case .slash:
                    pos += 1
                    guard let right = parseUnary(depth: depth + 1) else { return nil }
                    left = push(.div(left, right))
                default:
                    return left
                }
            }
            return left
        }

        /// Unary minus binds looser than `^` so `-x^2` parses as `-(x^2)`.
        mutating func parseUnary(depth: Int) -> Int? {
            guard checkDepth(depth), let tok = current else {
                if issue == nil { fail("unexpected end of expression") }
                return nil
            }
            switch tok.kind {
            case .plus:
                pos += 1
                return parseUnary(depth: depth + 1)
            case .minus:
                pos += 1
                guard let inner = parseUnary(depth: depth + 1) else { return nil }
                return push(.negate(inner))
            default:
                return parsePower(depth: depth)
            }
        }

        /// Right-associative exponentiation; allows `2^-3` by calling `parseUnary` on the right side.
        mutating func parsePower(depth: Int) -> Int? {
            guard checkDepth(depth), let base = parsePrimary(depth: depth) else { return nil }
            if let tok = current, case .caret = tok.kind {
                pos += 1
                guard let exp = parseUnary(depth: depth + 1) else { return nil }
                return push(.pow(base, exp))
            }
            return base
        }

        mutating func parsePrimary(depth: Int) -> Int? {
            guard checkDepth(depth), let tok = current else {
                if issue == nil { fail("unexpected end of expression") }
                return nil
            }
            switch tok.kind {
            case .number(let v):
                pos += 1
                if let next = current, case .ident(let rhs) = next.kind {
                    fail("no implicit multiplication; write `\(tok.text)*\(rhs)` instead of `\(tok.text) \(rhs)`")
                    return nil
                }
                if let next = current, case .leftParen = next.kind {
                    fail("no implicit multiplication; write `\(tok.text)*(...)`")
                    return nil
                }
                return push(.number(v))

            case .leftParen:
                pos += 1
                guard let inner = parseExpression(depth: depth + 1) else { return nil }
                guard let close = current, case .rightParen = close.kind else {
                    fail("missing `)` in expression")
                    return nil
                }
                pos += 1
                return inner

            case .ident(let name):
                pos += 1
                let lower = name.lowercased()
                if let next = current, case .leftParen = next.kind {
                    return parseCall(name: lower, rawName: name, depth: depth + 1)
                }
                switch lower {
                case "x":
                    return push(.variable)
                case "pi":
                    return push(.number(.pi))
                case "e":
                    return push(.number(2.718281828459045))
                default:
                    if FlowExpr.allFunctions.contains(lower) {
                        fail("function `\(name)` needs parentheses, such as `\(lower)(x)`")
                        return nil
                    }
                    let guess = FlowSyntax.closest(lower, in: ["x", "pi", "e"] + Array(FlowExpr.allFunctions))
                    fail("unknown name `\(name)` in expression" + FlowSyntax.didYouMean(guess))
                    return nil
                }

            default:
                fail("unexpected `\(tok.text)` in expression")
                return nil
            }
        }

        mutating func parseCall(name: String, rawName: String, depth: Int) -> Int? {
            guard FlowExpr.allFunctions.contains(name) else {
                let guess = FlowSyntax.closest(name, in: Array(FlowExpr.allFunctions))
                fail("unknown function `\(rawName)`" + FlowSyntax.didYouMean(guess))
                return nil
            }
            pos += 1 // consume `(`
            var args: [Int] = []
            if let next = current, case .rightParen = next.kind {
                pos += 1
            } else {
                while true {
                    guard let arg = parseExpression(depth: depth + 1) else { return nil }
                    args.append(arg)
                    if let next = current, case .comma = next.kind {
                        pos += 1
                        continue
                    }
                    guard let close = current, case .rightParen = close.kind else {
                        fail("missing `)` after arguments to `\(rawName)`")
                        return nil
                    }
                    pos += 1
                    break
                }
            }

            let expected: Int
            if FlowExpr.unaryFunctions.contains(name) { expected = 1 }
            else if FlowExpr.binaryFunctions.contains(name) { expected = 2 }
            else { expected = 3 }

            guard args.count == expected else {
                let word = expected == 1 ? "argument" : "arguments"
                fail("`\(name)` takes \(expected) \(word), got \(args.count)")
                return nil
            }
            switch expected {
            case 1: return push(.call1(name, args[0]))
            case 2: return push(.call2(name, args[0], args[1]))
            default: return push(.call3(name, args[0], args[1], args[2]))
            }
        }
    }
}
