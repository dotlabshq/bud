import Foundation

/// A small JSON model that keeps the key order and the way numbers are written.
/// When we edit the user's `settings.json`, only the part we add should change;
/// the order and format of all other keys stay as they were.
/// The output has the format Claude Code itself writes: `JSON.stringify(value, null, 2)`.
enum JSONValue: Equatable {
    case null
    case bool(Bool)
    case number(String)          // kept as written (1, 1.0, 1e3 ...)
    case string(String)
    case array([JSONValue])
    case object([Member])

    struct Member: Equatable {
        var key: String
        var value: JSONValue
    }

    // MARK: - Access

    var members: [Member]? { if case .object(let m) = self { return m } else { return nil } }
    var elements: [JSONValue]? { if case .array(let a) = self { return a } else { return nil } }
    var stringValue: String? { if case .string(let s) = self { return s } else { return nil } }

    /// Reads / writes an object field. An existing key is updated in place, a new one goes to the end,
    /// assigning `nil` deletes the key. On other values reading gives `nil` and writing is ignored.
    subscript(key: String) -> JSONValue? {
        get { members?.first { $0.key == key }?.value }
        set {
            guard var m = members else { return }
            if let i = m.firstIndex(where: { $0.key == key }) {
                if let newValue { m[i].value = newValue } else { m.remove(at: i) }
            } else if let newValue {
                m.append(Member(key: key, value: newValue))
            }
            self = .object(m)
        }
    }

    // MARK: - Parsing

    struct ParseError: Error, LocalizedError {
        let offset: Int
        let reason: String
        var errorDescription: String? { "Invalid JSON at byte \(offset): \(reason)" }
    }

    static func parse(_ data: Data) throws -> JSONValue {
        try parseWithStyle(data).value
    }

    /// Also returns the file's key separator: `": "` (JSON.stringify) or `" : "` (Foundation JSONSerialization).
    /// Writing with the same separator means only the changed lines differ.
    static func parseWithStyle(_ data: Data) throws -> (value: JSONValue, keySeparator: String) {
        var p = Parser(bytes: Array(data))
        if p.bytes.starts(with: [0xEF, 0xBB, 0xBF]) { p.i = 3 } // UTF-8 BOM
        let value = try p.parseValue()
        p.skipWhitespace()
        guard p.i == p.bytes.count else { throw p.error("unexpected trailing content") }
        return (value, p.spaceBeforeColon == true ? " : " : ": ")
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0
        var depth = 0
        var spaceBeforeColon: Bool?   // format seen at the first key

        func peek() -> UInt8? { i < bytes.count ? bytes[i] : nil }
        func error(_ reason: String) -> ParseError { ParseError(offset: i, reason: reason) }

        mutating func skipWhitespace() {
            while let c = peek(), c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 { i += 1 }
        }

        mutating func expect(_ literal: String) throws {
            for b in literal.utf8 {
                guard peek() == b else { throw error("expected '\(literal)'") }
                i += 1
            }
        }

        mutating func parseValue() throws -> JSONValue {
            skipWhitespace()
            guard let c = peek() else { throw error("expected a value") }
            switch c {
            case UInt8(ascii: "{"): return try parseObject()
            case UInt8(ascii: "["): return try parseArray()
            case UInt8(ascii: "\""): return .string(try parseString())
            case UInt8(ascii: "t"): try expect("true"); return .bool(true)
            case UInt8(ascii: "f"): try expect("false"); return .bool(false)
            case UInt8(ascii: "n"): try expect("null"); return .null
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return try parseNumber()
            default: throw error("unexpected character")
            }
        }

        mutating func enter() throws {
            depth += 1
            if depth > 512 { throw error("nested too deeply") }
        }

        mutating func parseObject() throws -> JSONValue {
            try enter(); defer { depth -= 1 }
            i += 1
            var members: [Member] = []
            skipWhitespace()
            if peek() == UInt8(ascii: "}") { i += 1; return .object(members) }
            while true {
                skipWhitespace()
                guard peek() == UInt8(ascii: "\"") else { throw error("expected a key") }
                let key = try parseString()
                let beforeColon = i
                skipWhitespace()
                if spaceBeforeColon == nil { spaceBeforeColon = i > beforeColon }
                try expect(":")
                let value = try parseValue()
                members.append(Member(key: key, value: value))
                skipWhitespace()
                if peek() == UInt8(ascii: ",") { i += 1; continue }
                try expect("}")
                return .object(members)
            }
        }

        mutating func parseArray() throws -> JSONValue {
            try enter(); defer { depth -= 1 }
            i += 1
            var items: [JSONValue] = []
            skipWhitespace()
            if peek() == UInt8(ascii: "]") { i += 1; return .array(items) }
            while true {
                items.append(try parseValue())
                skipWhitespace()
                if peek() == UInt8(ascii: ",") { i += 1; continue }
                try expect("]")
                return .array(items)
            }
        }

        mutating func parseNumber() throws -> JSONValue {
            let start = i
            if peek() == UInt8(ascii: "-") { i += 1 }
            func digits(_ p: inout Parser) -> Int {
                let s = p.i
                while let c = p.peek(), c >= 0x30 && c <= 0x39 { p.i += 1 }
                return p.i - s
            }
            guard digits(&self) > 0 else { throw error("expected a number") }
            if peek() == UInt8(ascii: ".") {
                i += 1
                guard digits(&self) > 0 else { throw error("expected a decimal digit") }
            }
            if let c = peek(), c == UInt8(ascii: "e") || c == UInt8(ascii: "E") {
                i += 1
                if let s = peek(), s == UInt8(ascii: "+") || s == UInt8(ascii: "-") { i += 1 }
                guard digits(&self) > 0 else { throw error("expected an exponent") }
            }
            return .number(String(decoding: bytes[start..<i], as: UTF8.self))
        }

        mutating func parseString() throws -> String {
            i += 1 // opening quote
            var out = [UInt8]()
            while true {
                guard let c = peek() else { throw error("unterminated string") }
                i += 1
                switch c {
                case UInt8(ascii: "\""):
                    return String(decoding: out, as: UTF8.self)
                case UInt8(ascii: "\\"):
                    guard let e = peek() else { throw error("unterminated escape") }
                    i += 1
                    switch e {
                    case UInt8(ascii: "\""): out.append(0x22)
                    case UInt8(ascii: "\\"): out.append(0x5C)
                    case UInt8(ascii: "/"): out.append(0x2F)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "u"):
                        var scalar = try hex4()
                        if (0xD800...0xDBFF).contains(scalar),
                           peek() == UInt8(ascii: "\\"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "u") {
                            let save = i
                            i += 2
                            let low = try hex4()
                            if (0xDC00...0xDFFF).contains(low) {
                                scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                            } else {
                                i = save
                            }
                        }
                        let u = Unicode.Scalar(scalar) ?? "\u{FFFD}"
                        out.append(contentsOf: Array(String(Character(u)).utf8))
                    default:
                        throw error("invalid escape")
                    }
                case 0x00..<0x20:
                    throw error("control character in string")
                default:
                    out.append(c)
                }
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count else { throw error("incomplete \\u escape") }
            var v: UInt32 = 0
            for _ in 0..<4 {
                let c = bytes[i]
                let d: UInt32
                switch c {
                case 0x30...0x39: d = UInt32(c - 0x30)
                case 0x41...0x46: d = UInt32(c - 0x41 + 10)
                case 0x61...0x66: d = UInt32(c - 0x61 + 10)
                default: throw error("invalid hex digit")
                }
                v = v * 16 + d
                i += 1
            }
            return v
        }
    }

    // MARK: - Writing

    /// Same format as `JSON.stringify(value, null, 2)`.
    func serialized(indent: String = "  ", keySeparator: String = ": ") -> String {
        var out = ""
        write(to: &out, indent: indent, sep: keySeparator, level: 0)
        return out
    }

    private func write(to out: inout String, indent: String, sep: String, level: Int) {
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n): out += n
        case .string(let s): Self.writeString(s, to: &out)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            let inner = String(repeating: indent, count: level + 1)
            out += "[\n"
            for (n, item) in items.enumerated() {
                out += inner
                item.write(to: &out, indent: indent, sep: sep, level: level + 1)
                out += n < items.count - 1 ? ",\n" : "\n"
            }
            out += String(repeating: indent, count: level) + "]"
        case .object(let members):
            if members.isEmpty { out += "{}"; return }
            let inner = String(repeating: indent, count: level + 1)
            out += "{\n"
            for (n, m) in members.enumerated() {
                out += inner
                Self.writeString(m.key, to: &out)
                out += sep
                m.value.write(to: &out, indent: indent, sep: sep, level: level + 1)
                out += n < members.count - 1 ? ",\n" : "\n"
            }
            out += String(repeating: indent, count: level) + "}"
        }
    }

    private static func writeString(_ s: String, to out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where u.value < 0x20:
                out += String(format: "\\u%04x", u.value)
            default:
                out.unicodeScalars.append(u)
            }
        }
        out += "\""
    }
}
