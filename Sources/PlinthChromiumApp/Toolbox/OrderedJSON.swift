import Foundation

/// JSON as it was written. JSONSerialization loses two things the tools need: the order of an object's
/// keys (generated classes and pretty responses keep it), and whether a number was whole (int or double).
indirect enum OrderedJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    /// The number as written, so it prints back unchanged.
    case number(String)
    case string(String)
    case array([OrderedJSON])
    case object([Member])

    struct Member: Equatable, Sendable {
        var key: String
        var value: OrderedJSON
    }

    var isWholeNumber: Bool {
        guard case .number(let literal) = self else { return false }
        return !literal.contains(where: { $0 == "." || $0 == "e" || $0 == "E" })
    }

    subscript(key: String) -> OrderedJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first(where: { $0.key == key })?.value
    }
}

/// Why some text isn't JSON, and where (1-based).
struct JSONParseError: Error, Equatable, CustomStringConvertible {
    var message: String
    var line: Int
    var column: Int
    var description: String { "\(message) (line \(line), column \(column))" }
}

extension OrderedJSON {
    /// Reads JSON. It also takes what people paste from code: comments and trailing commas.
    static func parse(_ text: String) throws -> OrderedJSON {
        var parser = JSONReader(bytes: Array(text.utf8))
        return try parser.document()
    }

    static func parse(_ data: Data) throws -> OrderedJSON {
        var parser = JSONReader(bytes: Array(data))
        return try parser.document()
    }
}

private struct JSONReader {
    let bytes: [UInt8]
    var i = 0
    var depth = 0

    init(bytes: [UInt8]) {
        // A byte order mark isn't part of the JSON.
        self.bytes = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? Array(bytes.dropFirst(3)) : bytes
    }

    mutating func document() throws -> OrderedJSON {
        skipSpace()
        guard i < bytes.count else { throw fail("There's no JSON here") }
        let value = try readValue()
        skipSpace()
        if i < bytes.count { throw fail("Unexpected text after the JSON") }
        return value
    }

    func fail(_ message: String) -> JSONParseError {
        var line = 1, column = 1
        for b in bytes[..<min(i, bytes.count)] {
            if b == 0x0A { line += 1; column = 1 } else if b & 0xC0 != 0x80 { column += 1 }
        }
        return JSONParseError(message: message, line: line, column: column)
    }

    mutating func skipSpace() {
        while i < bytes.count {
            switch bytes[i] {
            case 0x20, 0x09, 0x0A, 0x0D: i += 1
            case 0x2F where i + 1 < bytes.count && bytes[i + 1] == 0x2F:   // a // comment
                while i < bytes.count && bytes[i] != 0x0A { i += 1 }
            case 0x2F where i + 1 < bytes.count && bytes[i + 1] == 0x2A:   // a /* comment */
                i += 2
                while i + 1 < bytes.count && !(bytes[i] == 0x2A && bytes[i + 1] == 0x2F) { i += 1 }
                i = min(i + 2, bytes.count)
            default: return
            }
        }
    }

    mutating func readValue() throws -> OrderedJSON {
        guard i < bytes.count else { throw fail("The JSON ends too soon") }
        switch bytes[i] {
        case UInt8(ascii: "{"): return try readObject()
        case UInt8(ascii: "["): return try readArray()
        case UInt8(ascii: "\""): return .string(try readString())
        case UInt8(ascii: "t"): try expect("true"); return .bool(true)
        case UInt8(ascii: "f"): try expect("false"); return .bool(false)
        case UInt8(ascii: "n"): try expect("null"); return .null
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .number(try readNumber())
        default: throw fail("Expected a value")
        }
    }

    mutating func expect(_ word: String) throws {
        let w = Array(word.utf8)
        guard i + w.count <= bytes.count, Array(bytes[i..<i + w.count]) == w else { throw fail("Expected a value") }
        i += w.count
    }

    mutating func readObject() throws -> OrderedJSON {
        depth += 1
        defer { depth -= 1 }
        if depth > 512 { throw fail("The JSON is nested too deeply") }
        i += 1
        var members: [OrderedJSON.Member] = []
        skipSpace()
        if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
        while true {
            skipSpace()
            guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw fail("Expected a key in double quotes") }
            let key = try readString()
            skipSpace()
            guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail("Expected : after the key") }
            i += 1
            skipSpace()
            members.append(.init(key: key, value: try readValue()))
            skipSpace()
            guard i < bytes.count else { throw fail("The object isn't closed with }") }
            if bytes[i] == UInt8(ascii: ",") {
                i += 1
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }   // a trailing comma
                continue
            }
            if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
            throw fail("Expected , or } in the object")
        }
    }

    mutating func readArray() throws -> OrderedJSON {
        depth += 1
        defer { depth -= 1 }
        if depth > 512 { throw fail("The JSON is nested too deeply") }
        i += 1
        var items: [OrderedJSON] = []
        skipSpace()
        if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
        while true {
            skipSpace()
            items.append(try readValue())
            skipSpace()
            guard i < bytes.count else { throw fail("The list isn't closed with ]") }
            if bytes[i] == UInt8(ascii: ",") {
                i += 1
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                continue
            }
            if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
            throw fail("Expected , or ] in the list")
        }
    }

    mutating func readNumber() throws -> String {
        let start = i
        if bytes[i] == UInt8(ascii: "-") { i += 1 }
        func digits() -> Int {
            let s = i
            while i < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[i]) { i += 1 }
            return i - s
        }
        guard digits() > 0 else { throw fail("Expected a number") }
        if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
            i += 1
            guard digits() > 0 else { throw fail("Expected digits after the decimal point") }
        }
        if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
            i += 1
            if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
            guard digits() > 0 else { throw fail("Expected digits in the exponent") }
        }
        return String(decoding: bytes[start..<i], as: UTF8.self)
    }

    mutating func readString() throws -> String {
        i += 1
        var out: [UInt8] = []
        while true {
            guard i < bytes.count else { throw fail("The text isn't closed with \"") }
            let b = bytes[i]
            if b == UInt8(ascii: "\"") { i += 1; break }
            if b == UInt8(ascii: "\\") {
                i += 1
                guard i < bytes.count else { throw fail("The text isn't closed with \"") }
                let e = bytes[i]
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
                    if (0xD800...0xDBFF).contains(scalar), i + 1 < bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") {
                        i += 2
                        let low = try hex4()
                        if (0xDC00...0xDFFF).contains(low) { scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00) }
                    }
                    out.append(contentsOf: Array(String(Unicode.Scalar(scalar).map(Character.init) ?? "\u{FFFD}").utf8))
                default: throw fail("Unknown escape \\\(Character(Unicode.Scalar(e)))")
                }
                continue
            }
            if b < 0x20 && b != 0x09 { throw fail("A line break inside text needs \\n") }
            out.append(b)
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    mutating func hex4() throws -> UInt32 {
        guard i + 4 <= bytes.count, let value = UInt32(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else {
            throw fail("Expected four hex digits after \\u")
        }
        i += 4
        return value
    }
}

// MARK: Writing

extension OrderedJSON {
    /// What a piece of printed JSON is, for colouring it.
    enum Token { case punctuation, key, string, number, literal }

    /// Prints the JSON, `indent` spaces deep (0 for one line), handing each piece to `emit`.
    func write(indent: Int = 2, _ emit: (String, Token) -> Void) {
        write(level: 0, indent: indent, emit)
    }

    private func write(level: Int, indent: Int, _ emit: (String, Token) -> Void) {
        let newline = indent > 0 ? "\n" : ""
        let pad = { (n: Int) in String(repeating: " ", count: n * indent) }
        switch self {
        case .null: emit("null", .literal)
        case .bool(let b): emit(b ? "true" : "false", .literal)
        case .number(let n): emit(n, .number)
        case .string(let s): emit(Self.quoted(s), .string)
        case .array(let items):
            if items.isEmpty { emit("[]", .punctuation); return }
            emit("[" + newline, .punctuation)
            for (n, item) in items.enumerated() {
                emit(pad(level + 1), .punctuation)
                item.write(level: level + 1, indent: indent, emit)
                emit((n < items.count - 1 ? "," : "") + newline, .punctuation)
            }
            emit(pad(level) + "]", .punctuation)
        case .object(let members):
            if members.isEmpty { emit("{}", .punctuation); return }
            emit("{" + newline, .punctuation)
            for (n, member) in members.enumerated() {
                emit(pad(level + 1), .punctuation)
                emit(Self.quoted(member.key), .key)
                emit(indent > 0 ? ": " : ":", .punctuation)
                member.value.write(level: level + 1, indent: indent, emit)
                emit((n < members.count - 1 ? "," : "") + newline, .punctuation)
            }
            emit(pad(level) + "}", .punctuation)
        }
    }

    func text(indent: Int = 2) -> String {
        var out = ""
        write(indent: indent) { piece, _ in out += piece }
        return out
    }

    static func quoted(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}
