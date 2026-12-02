import Foundation
import yyjson

public enum WireDecodingError: Swift.Error, Equatable {
    case invalidJSON(byteOffset: Int)
    case expectedObject
    case expectedArray
    case expectedString
    case expectedBoolean
    case expectedInteger
    case expectedFiniteNumber
    case missingField(String)
    case duplicateField(String)
    case unknownName(String)
    indirect case invalidField(String, WireDecodingError)
}

/// An immutable view of one JSON value. Child values keep the parsed document alive.
public struct JSONValue: @unchecked Sendable, Equatable {
    public enum Kind: Equatable, Sendable {
        case null
        case bool(Bool)
        /// The validated JSON number token, including its original exponent and sign.
        case number(String)
        case string(String)
        case array([JSONValue])
        case object([Member])
    }

    public struct Member: Equatable, Sendable {
        public let name: String
        public let value: JSONValue

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.value == rhs.value
        }
    }

    /// The C document is immutable after parsing. All operations on it are reads
    /// with local iterators, and all node views retain this owner.
    private final class Document {
        let pointer: Swift.UnsafeMutablePointer<yyjson_doc>

        init(_ pointer: Swift.UnsafeMutablePointer<yyjson_doc>) {
            self.pointer = pointer
        }

        deinit { yyjson_doc_free(pointer) }
    }

    private let document: Document
    private let node: Swift.UnsafeMutablePointer<yyjson_val>

    private init(document: Document, node: Swift.UnsafeMutablePointer<yyjson_val>) {
        self.document = document
        self.node = node
    }

    /// Parse one strict UTF-8 JSON document.
    public static func parse(_ data: Data) throws(WireDecodingError) -> Self {
        var error = yyjson_read_err()
        // The parser owns its output storage when INSITU is absent, and reads
        // the input without modifying it.
        let parsed = data.withUnsafeBytes { bytes in
            yyjson_read_opts(
                Swift.UnsafeMutablePointer(mutating: bytes.bindMemory(to: Swift.CChar.self).baseAddress),
                bytes.count, Swift.UInt32(YYJSON_READ_NUMBER_AS_RAW), nil, &error)
        }
        guard let parsed else { throw .invalidJSON(byteOffset: error.pos) }
        let document = Document(parsed)
        // A successful whole-document parse has a root.
        guard let root = yyjson_doc_get_root(parsed) else { throw .invalidJSON(byteOffset: 0) }
        return Self(document: document, node: root)
    }

    private static func text(
        _ bytes: Swift.UnsafePointer<Swift.CChar>, at node: Swift.UnsafeMutablePointer<yyjson_val>
    ) -> String {
        let buffer = Swift.UnsafeRawBufferPointer(start: bytes, count: yyjson_get_len(node))
        return String(decoding: buffer, as: Swift.UTF8.self)
    }

    public var kind: Kind {
        withExtendedLifetime(document) {
            if yyjson_is_null(node) { return .null }
            if yyjson_is_bool(node) { return .bool(yyjson_get_bool(node)) }
            if let raw = yyjson_get_raw(node) { return .number(Self.text(raw, at: node)) }
            if let string = yyjson_get_str(node) { return .string(Self.text(string, at: node)) }
            if yyjson_is_arr(node) {
                var children: [JSONValue] = []
                var iterator = yyjson_arr_iter_with(node)
                while let child = yyjson_arr_iter_next(&iterator) {
                    children.append(Self(document: document, node: child))
                }
                return .array(children)
            }
            // All numbers enter as raw tokens and the other scalar kinds
            // and arrays were handled above.
            precondition(yyjson_is_obj(node))
            var fields: [Member] = []
            var iterator = yyjson_obj_iter_with(node)
            while let key = yyjson_obj_iter_next(&iterator) {
                // An object iterator returns a string key with its value.
                let name = Self.text(yyjson_get_str(key)!, at: key)
                let value = Self(document: document, node: yyjson_obj_iter_get_val(key)!)
                fields.append(Member(name: name, value: value))
            }
            return .object(fields)
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        // Keep deep open JSON on the heap instead of recursing down it.
        var pending = [(lhs, rhs)]
        while let (left, right) = pending.popLast() {
            if left.node == right.node && left.document === right.document { continue }
            switch (left.kind, right.kind) {
            case (.null, .null):
                break
            case (.bool(let a), .bool(let b)):
                if a != b { return false }
            case (.number(let a), .number(let b)), (.string(let a), .string(let b)):
                if !a.utf8.elementsEqual(b.utf8) { return false }
            case (.array(let a), .array(let b)):
                guard a.count == b.count else { return false }
                pending.append(contentsOf: zip(a, b))
            case (.object(let a), .object(let b)):
                guard a.count == b.count else { return false }
                for (x, y) in zip(a, b) {
                    guard x.name.utf8.elementsEqual(y.name.utf8) else { return false }
                    pending.append((x.value, y.value))
                }
            default:
                return false
            }
        }
        return true
    }

    func requireObject() throws(WireDecodingError) {
        guard withExtendedLifetime(document, { yyjson_is_obj(node) }) else { throw .expectedObject }
    }

    private func field(_ key: String) throws(WireDecodingError) -> JSONValue? {
        try requireObject()
        defer { withExtendedLifetime(document) {} }
        var match: JSONValue?
        var iterator = yyjson_obj_iter_with(node)
        while let field = yyjson_obj_iter_next(&iterator) {
            let name = Self.text(yyjson_get_str(field)!, at: field)
            if name.utf8.elementsEqual(key.utf8) {
                guard match == nil else { throw .duplicateField(key) }
                match = Self(document: document, node: yyjson_obj_iter_get_val(field)!)
            }
        }
        return match
    }

    func required<T: WireValue>(_ key: String) throws(WireDecodingError) -> T {
        guard let value = try field(key) else { throw .missingField(key) }
        do { return try T(wire: value) } catch { throw .invalidField(key, error) }
    }

    func optional<T: WireValue>(_ key: String) throws(WireDecodingError) -> T? {
        guard let value = try field(key), !value.isNull else { return nil }
        do { return try T(wire: value) } catch { throw .invalidField(key, error) }
    }

    fileprivate var isNull: Bool {
        withExtendedLifetime(document) { yyjson_is_null(node) }
    }

    func copy(into target: Swift.UnsafeMutablePointer<yyjson_mut_doc>) -> Swift.UnsafeMutablePointer<yyjson_mut_val>? {
        withExtendedLifetime(document) { yyjson_val_mut_copy(target, node) }
    }
}

/// The generated ATD projections read from the same JSON document.
public protocol WireValue {
    init(wire: JSONValue) throws(WireDecodingError)
}

public extension WireValue {
    /// Decode one UTF-8 JSON document.
    static func decode(_ data: Data) throws(WireDecodingError) -> Self {
        try Self(wire: JSONValue.parse(data))
    }
}

extension JSONValue: WireValue {
    public init(wire: JSONValue) { self = wire }
}

extension String: WireValue {
    public init(wire: JSONValue) throws(WireDecodingError) {
        guard case .string(let value) = wire.kind else { throw .expectedString }
        self = value
    }
}

extension Bool: WireValue {
    public init(wire: JSONValue) throws(WireDecodingError) {
        guard case .bool(let value) = wire.kind else { throw .expectedBoolean }
        self = value
    }
}

extension Int: WireValue {
    public init(wire: JSONValue) throws(WireDecodingError) {
        guard case .number(let token) = wire.kind, let value = Int(token) else { throw .expectedInteger }
        self = value
    }
}

extension Double: WireValue {
    public init(wire: JSONValue) throws(WireDecodingError) {
        guard case .number(let token) = wire.kind, let value = Double(token), value.isFinite else {
            throw .expectedFiniteNumber
        }
        self = value
    }
}

extension Swift.Array: WireValue where Element: WireValue {
    public init(wire: JSONValue) throws(WireDecodingError) {
        guard case .array(let values) = wire.kind else { throw .expectedArray }
        self = []
        reserveCapacity(values.count)
        for value in values {
            append(try Element(wire: value))
        }
    }
}

extension Swift.Optional: WireValue where Wrapped: WireValue {
    public init(wire: JSONValue) throws(WireDecodingError) {
        self = wire.isNull ? .none : .some(try Wrapped(wire: wire))
    }
}
