import Foundation

/// Reads the plain data inside a Python pickle. Nothing is ever executed or instantiated: classes are kept
/// only as names, and any instruction outside this small set is an error.
struct PickleReader {
    enum Failure: LocalizedError {
        case truncated
        case malformed
        case unsupportedInstruction(UInt8)

        var errorDescription: String? {
            switch self {
            case .truncated: "The note data is incomplete."
            case .malformed: "The note data is malformed."
            case .unsupportedInstruction(let code): "The note data uses an unsupported instruction (\(code))."
            }
        }
    }

    /// Reference type because pickles fill containers after storing them in the memo.
    final class Container {
        var items: [Value] = []
        var fields: [String: Value] = [:]
    }

    enum Value {
        case none
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
        case bytes(Data)
        case list(Container)
        case tuple([Value])
        /// Dictionaries with string keys, and objects represented by their attributes.
        case object(Container)
        case className(String)

        subscript(_ field: String) -> Value {
            if case .object(let container) = self { container.fields[field] ?? .none } else { .none }
        }

        var string: String? {
            switch self {
            case .string(let value): value
            case .bytes(let value): String(data: value, encoding: .utf8)
            default: nil
            }
        }

        var int: Int? {
            switch self {
            case .int(let value): value
            case .double(let value): Int(exactly: value.rounded())
            default: nil
            }
        }

        var data: Data? { if case .bytes(let value) = self { value } else { nil } }

        var items: [Value] {
            switch self {
            case .list(let container): container.items
            case .tuple(let values): values
            default: []
            }
        }
    }

    private let bytes: [UInt8]
    private var position = 0
    private var stack: [Value] = []
    private var marks: [Int] = []
    private var memo: [Int: Value] = [:]

    static func read(_ data: Data) throws -> Value {
        var reader = PickleReader(bytes: [UInt8](data))
        return try reader.run()
    }

    private init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    private mutating func run() throws -> Value {
        while true {
            let code = try take(1)[0]
            switch code {
            case 0x80: _ = try take(1) // PROTO
            case 0x95: _ = try take(8) // FRAME
            case UInt8(ascii: "."): return try pop()
            case UInt8(ascii: "("): marks.append(stack.count)
            case UInt8(ascii: "0"): _ = try pop()

            case UInt8(ascii: "N"): stack.append(.none)
            case 0x88: stack.append(.bool(true))
            case 0x89: stack.append(.bool(false))
            case UInt8(ascii: "K"): stack.append(.int(try length(1)))
            case UInt8(ascii: "M"): stack.append(.int(try length(2)))
            case UInt8(ascii: "J"): stack.append(.int(try signedInteger(byteCount: 4)))
            case 0x8A: stack.append(.int(try signedInteger(byteCount: try length(1))))
            case UInt8(ascii: "G"):
                let bits = try take(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                stack.append(.double(Double(bitPattern: bits)))

            case 0x8C: stack.append(.string(try string(length(1))))
            case UInt8(ascii: "X"): stack.append(.string(try string(length(4))))
            case 0x8D: stack.append(.string(try string(length(8))))
            case UInt8(ascii: "C"): stack.append(.bytes(Data(try take(length(1)))))
            case UInt8(ascii: "B"): stack.append(.bytes(Data(try take(length(4)))))
            case 0x8E: stack.append(.bytes(Data(try take(length(8)))))

            case UInt8(ascii: "]"), 0x8F: stack.append(.list(Container()))
            case UInt8(ascii: "}"): stack.append(.object(Container()))
            case UInt8(ascii: "a"): try append([try pop()])
            case UInt8(ascii: "e"), 0x90: try append(try popToMark())
            case UInt8(ascii: "s"):
                let value = try pop(), key = try pop()
                try setFields([key, value])
            case UInt8(ascii: "u"): try setFields(try popToMark())
            case UInt8(ascii: ")"): stack.append(.tuple([]))
            case UInt8(ascii: "t"): stack.append(.tuple(try popToMark()))
            case 0x85...0x87:
                let values = try (0..<Int(code - 0x84)).map { _ in try pop() }
                stack.append(.tuple(values.reversed()))

            case UInt8(ascii: "q"): memo[try length(1)] = try top()
            case UInt8(ascii: "r"): memo[try length(4)] = try top()
            case 0x94: memo[memo.count] = try top()
            case UInt8(ascii: "h"): stack.append(try recall(length(1)))
            case UInt8(ascii: "j"): stack.append(try recall(length(4)))

            case 0x93:
                guard case .string(let name) = try pop(), case .string(let module) = try pop() else { throw Failure.malformed }
                stack.append(.className("\(module).\(name)"))
            case 0x81:
                guard case .tuple = try pop(), case .className = try pop() else { throw Failure.malformed }
                stack.append(.object(Container()))
            case UInt8(ascii: "b"): try build()
            default: throw Failure.unsupportedInstruction(code)
            }
        }
    }

    /// Copies the pickled attributes into the object below them on the stack.
    private mutating func build() throws {
        let state = try pop()
        guard case .object(let target) = try top() else { throw Failure.malformed }
        let parts = if case .tuple(let values) = state { values } else { [state] }
        for case .object(let source) in parts {
            target.fields.merge(source.fields) { _, new in new }
        }
    }

    private mutating func append(_ values: [Value]) throws {
        guard case .list(let container) = try top() else { throw Failure.malformed }
        container.items += values
    }

    private mutating func setFields(_ pairs: [Value]) throws {
        guard case .object(let container) = try top(), pairs.count.isMultiple(of: 2) else { throw Failure.malformed }
        for index in stride(from: 0, to: pairs.count, by: 2) {
            if let key = pairs[index].string { container.fields[key] = pairs[index + 1] }
        }
    }

    private func top() throws -> Value {
        guard let value = stack.last else { throw Failure.malformed }
        return value
    }

    private mutating func pop() throws -> Value {
        guard let value = stack.popLast() else { throw Failure.malformed }
        return value
    }

    private mutating func popToMark() throws -> [Value] {
        guard let mark = marks.popLast(), mark <= stack.count else { throw Failure.malformed }
        defer { stack.removeSubrange(mark...) }
        return Array(stack[mark...])
    }

    private func recall(_ index: Int) throws -> Value {
        guard let value = memo[index] else { throw Failure.malformed }
        return value
    }

    private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.count - position else { throw Failure.truncated }
        defer { position += count }
        // Rebased so callers can index from zero.
        return ArraySlice(Array(bytes[position..<(position + count)]))
    }

    private mutating func length(_ byteCount: Int) throws -> Int {
        let value = try take(byteCount).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard let length = Int(exactly: value) else { throw Failure.malformed }
        return length
    }

    private mutating func signedInteger(byteCount: Int) throws -> Int {
        guard byteCount <= 8 else { throw Failure.malformed }
        guard byteCount > 0 else { return 0 }
        let raw = try take(byteCount).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let shift = UInt64(64 - byteCount * 8)
        return Int(Int64(bitPattern: raw << shift) >> Int64(shift))
    }

    private mutating func string(_ byteCount: Int) throws -> String {
        String(decoding: try take(byteCount), as: UTF8.self)
    }
}
