import Foundation

/// The AutoMulti formula mini-language: turns the data bytes of a diagnostic response into one number.
///
/// A line-for-line port of `obd-data/tools/obd_formula.py` (the reference implementation, see FORMULA.md in
/// the data package). A formula is a pure arithmetic expression over byte variables (`A` = first data byte)
/// and a fixed function list; it is parsed here and never handed to an interpreter. Both implementations
/// must pass `vectors/formula_conformance.json`.
///
///     expr    := term (('+' | '-') term)*
///     term    := unary (('*' | '/') unary)*
///     unary   := ('-' | '+') unary | primary
///     primary := NUMBER | VAR | FUNC '(' expr (',' expr)* ')' | '(' expr ')'
struct Formula {
    enum Failure: Error, Equatable {
        /// The text is not a formula, or it cannot be evaluated (division by zero, bad bit index).
        case invalid(String)
        /// The formula refers to a byte the response does not contain.
        case insufficientData(needed: Int, got: Int)
    }

    indirect enum Node {
        case num(Double)
        case variable(Int)
        case neg(Node)
        case bin(Character, Node, Node)
        case call(String, [Node])
    }

    static let maxLength = 512
    static let maxDepth = 32
    /// Hex literals are masks and ids, never wider than 32 bits.
    static let maxHexDigits = 8
    static let maxDecimalChars = 20

    static let arity: [String: Int] = [
        "u16": 2, "u24": 3, "u32": 4, "s8": 1, "s16": 2, "s24": 3, "s32": 4,
        "bit": 2, "bits": 3, "band": 2, "bor": 2, "shl": 2, "shr": 2,
        "min": 2, "max": 2, "abs": 1, "byte": 1,
    ]

    let text: String
    let tree: Node
    /// How many data bytes the formula reads through letter variables (`byte(i)` is not counted).
    let needs: Int

    init(_ text: String) throws {
        self.text = text
        var parser = Parser(tokens: try Formula.tokenize(text))
        tree = try parser.parse()
        needs = Formula.bytesNeeded(tree)
    }

    func callAsFunction(_ data: [UInt8]) throws -> Double {
        let value = try Formula.eval(tree, data)
        guard value.isFinite else { throw Failure.invalid("result is not a finite number") }
        return value
    }

    static func evaluate(_ text: String, _ data: [UInt8]) throws -> Double {
        try Formula(text)(data)
    }

    /// `A` -> 0 ... `Z` -> 25, `AA` -> 26 ... `AZ` -> 51, `BA` -> 52 (the Torque convention).
    static func variableIndex(_ name: String) -> Int {
        let u = Array(name.utf8)
        if u.count == 1 { return Int(u[0]) - 65 }
        return (Int(u[0]) - 64) * 26 + (Int(u[1]) - 65)
    }

    // MARK: Tokens

    enum Token: Equatable {
        case sym(Character)
        case num(String)
        case variable(String)
        case fn(String)
        case end
    }

    static func tokenize(_ text: String) throws -> [Token] {
        let s = Array(text.unicodeScalars)
        guard s.count <= maxLength else { throw Failure.invalid("formula too long") }
        func isDigit(_ c: Unicode.Scalar) -> Bool { c >= "0" && c <= "9" }
        func isHex(_ c: Unicode.Scalar) -> Bool {
            isDigit(c) || (c >= "a" && c <= "f") || (c >= "A" && c <= "F")
        }
        func str(_ i: Int, _ j: Int) -> String { String(String.UnicodeScalarView(s[i..<j])) }
        var out: [Token] = []
        var i = 0
        let n = s.count
        while i < n {
            let c = s[i]
            if c == " " || c == "\t" {
                i += 1
            } else if "+-*/(),".unicodeScalars.contains(c) {
                out.append(.sym(Character(c)))
                i += 1
            } else if isDigit(c) || c == "." {
                var j = i
                if c == "0", i + 1 < n, s[i + 1] == "x" || s[i + 1] == "X" {
                    j = i + 2
                    while j < n, isHex(s[j]) { j += 1 }
                    if j == i + 2 { throw Failure.invalid("empty hex literal") }
                    if j - i - 2 > maxHexDigits { throw Failure.invalid("hex literal too long") }
                } else {
                    var dots = 0
                    while j < n, isDigit(s[j]) || s[j] == "." {
                        if s[j] == "." { dots += 1 }
                        j += 1
                    }
                    if dots > 1 || str(i, j) == "." || j - i > maxDecimalChars { throw Failure.invalid("bad number '\(str(i, j))'") }
                }
                out.append(.num(str(i, j)))
                i = j
            } else if c >= "A" && c <= "Z" {
                var j = i
                while j < n, s[j] >= "A", s[j] <= "Z" { j += 1 }
                if j - i > 2 { throw Failure.invalid("unknown variable '\(str(i, j))'") }
                out.append(.variable(str(i, j)))
                i = j
            } else if c >= "a" && c <= "z" {
                var j = i
                while j < n, (s[j] >= "a" && s[j] <= "z") || isDigit(s[j]) { j += 1 }
                out.append(.fn(str(i, j)))
                i = j
            } else {
                throw Failure.invalid("unexpected character '\(c)'")
            }
        }
        out.append(.end)
        return out
    }

    // MARK: Parser

    struct Parser {
        let tokens: [Token]
        var pos = 0
        var depth = 0

        init(tokens: [Token]) { self.tokens = tokens }

        var peek: Token { tokens[pos] }

        mutating func take() -> Token {
            let t = tokens[pos]
            pos += 1
            return t
        }

        mutating func expect(_ c: Character) throws {
            guard take() == .sym(c) else { throw Failure.invalid("expected '\(c)'") }
        }

        mutating func parse() throws -> Node {
            let node = try expr()
            guard peek == .end else { throw Failure.invalid("unexpected trailing input") }
            return node
        }

        mutating func expr() throws -> Node {
            depth += 1
            if depth > Formula.maxDepth { throw Failure.invalid("formula nested too deeply") }
            var node = try term()
            while peek == .sym("+") || peek == .sym("-") {
                guard case .sym(let op) = take() else { break }
                node = .bin(op, node, try term())
            }
            depth -= 1
            return node
        }

        mutating func term() throws -> Node {
            var node = try unary()
            while peek == .sym("*") || peek == .sym("/") {
                guard case .sym(let op) = take() else { break }
                node = .bin(op, node, try unary())
            }
            return node
        }

        mutating func unary() throws -> Node {
            if peek == .sym("-") {
                _ = take()
                depth += 1
                if depth > Formula.maxDepth { throw Failure.invalid("formula nested too deeply") }
                let node = Node.neg(try unary())
                depth -= 1
                return node
            }
            if peek == .sym("+") {
                _ = take()
                return try unary()
            }
            return try primary()
        }

        mutating func primary() throws -> Node {
            switch take() {
            case .num(let text):
                if text.hasPrefix("0x") || text.hasPrefix("0X") {
                    guard let v = UInt64(text.dropFirst(2), radix: 16) else {
                        throw Failure.invalid("bad number '\(text)'")
                    }
                    return .num(Double(v))
                }
                guard let v = Double(text) else { throw Failure.invalid("bad number '\(text)'") }
                return .num(v)
            case .variable(let name):
                return .variable(Formula.variableIndex(name))
            case .fn(let name):
                guard let arity = Formula.arity[name] else { throw Failure.invalid("unknown function '\(name)'") }
                try expect("(")
                var args = [try expr()]
                while peek == .sym(",") {
                    _ = take()
                    args.append(try expr())
                }
                try expect(")")
                guard args.count == arity else { throw Failure.invalid("\(name)() takes \(arity) argument(s)") }
                return .call(name, args)
            case .sym("("):
                let node = try expr()
                try expect(")")
                return node
            default:
                throw Failure.invalid("expected a value")
            }
        }
    }

    // MARK: Evaluation

    static func bytesNeeded(_ node: Node) -> Int {
        switch node {
        case .num: return 0
        case .variable(let i): return i + 1
        case .neg(let a): return bytesNeeded(a)
        case .bin(_, let a, let b): return max(bytesNeeded(a), bytesNeeded(b))
        case .call(_, let args): return args.map(bytesNeeded).max() ?? 0
        }
    }

    private static func int(_ x: Double) throws -> Int64 {
        guard x.isFinite, abs(x) < 9_007_199_254_740_992 else {
            throw Failure.invalid("bit operation on a non-integer value")
        }
        return Int64(x)  // truncates toward zero, like Python's int()
    }

    private static func bigEndian(_ args: [Double]) throws -> Int64 {
        var value: Int64 = 0
        for a in args { value = (value << 8) | (try int(a) & 0xFF) }
        return value
    }

    static func eval(_ node: Node, _ data: [UInt8]) throws -> Double {
        switch node {
        case .num(let v):
            return v
        case .variable(let i):
            guard i < data.count else { throw Failure.insufficientData(needed: i, got: data.count) }
            return Double(data[i])
        case .neg(let a):
            return -(try eval(a, data))
        case .bin(let op, let l, let r):
            let a = try eval(l, data)
            let b = try eval(r, data)
            switch op {
            case "+": return a + b
            case "-": return a - b
            case "*": return a * b
            default:
                if b == 0 { throw Failure.invalid("division by zero") }
                return a / b
            }
        case .call(let name, let nodes):
            let args = try nodes.map { try eval($0, data) }
            switch name {
            case "u16", "u24", "u32":
                return Double(try bigEndian(args))
            case "s8", "s16", "s24", "s32":
                let bits = Int64(8 * args.count)
                let value = try bigEndian(args)
                return Double(value & (1 << (bits - 1)) != 0 ? value - (1 << bits) : value)
            case "bit":
                let n = try int(args[1])
                guard n >= 0, n < 53 else { throw Failure.invalid("bit index out of range") }
                return Double((try int(args[0]) >> n) & 1)
            case "bits":
                let lo = try int(args[1])
                let count = try int(args[2])
                guard lo >= 0, lo < 53, count > 0, count <= 32 else { throw Failure.invalid("bit range out of range") }
                return Double((try int(args[0]) >> lo) & ((1 << count) - 1))
            case "band":
                return Double(try int(args[0]) & (try int(args[1])))
            case "bor":
                return Double(try int(args[0]) | (try int(args[1])))
            case "shl", "shr":
                let n = try int(args[1])
                guard n >= 0, n < 53 else { throw Failure.invalid("shift out of range") }
                let value = try int(args[0])
                if name == "shr" { return Double(value >> n) }
                let (shifted, overflow) = value.multipliedReportingOverflow(by: Int64(1) << n)
                // Python integers do not overflow; past 2^63 the reference yields a float that large.
                return overflow ? Double(value) * Double(sign: .plus, exponent: Int(n), significand: 1) : Double(shifted)
            case "min": return Swift.min(args[0], args[1])
            case "max": return Swift.max(args[0], args[1])
            case "abs": return abs(args[0])
            case "byte":
                let i = try int(args[0])
                guard i >= 0, i < Int64(data.count) else {
                    throw Failure.insufficientData(needed: Int(max(0, i)), got: data.count)
                }
                return Double(data[Int(i)])
            default:
                throw Failure.invalid("unknown function '\(name)'")
            }
        }
    }
}
