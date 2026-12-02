import Foundation
import yyjson

public enum WireEncodingError: Swift.Error, Equatable {
    case nonFiniteNumber
    case couldNotWriteJSON
}

protocol WireWritable {
    func writeWire(to writer: WireWriter) throws(WireEncodingError) -> WireWriter.Node
}

// One document owns every node until its UTF-8 output has been copied.
final class WireWriter {
    typealias Node = Swift.UnsafeMutablePointer<yyjson_mut_val>
    private let document: Swift.UnsafeMutablePointer<yyjson_mut_doc>

    private init() throws(WireEncodingError) {
        guard let document = yyjson_mut_doc_new(nil) else { throw .couldNotWriteJSON }
        self.document = document
    }

    deinit { yyjson_mut_doc_free(document) }

    static func encode(_ value: any WireWritable) throws(WireEncodingError) -> Data {
        let writer = try WireWriter()
        yyjson_mut_doc_set_root(writer.document, try value.writeWire(to: writer))
        var length = 0
        guard let bytes = yyjson_mut_write(writer.document, 0, &length) else { throw .couldNotWriteJSON }
        defer { free(bytes) }
        return Data(bytes: bytes, count: length)
    }

    private func require(_ node: Node?) throws(WireEncodingError) -> Node {
        guard let node else { throw .couldNotWriteJSON }
        return node
    }

    func object(_ fields: [(String, (any WireWritable)?)]) throws(WireEncodingError) -> Node {
        let object = try require(yyjson_mut_obj(document))
        for (name, field) in fields {
            guard let field else { continue }
            let key = try string(name)
            let value = try field.writeWire(to: self)
            guard yyjson_mut_obj_add(object, key, value) else { throw .couldNotWriteJSON }
        }
        return object
    }

    func tagged(_ tag: String, key: String, payload: Node) throws(WireEncodingError) -> Node {
        let key = try string(key)
        let tag = try string(tag)
        guard yyjson_mut_obj_insert(payload, key, tag, 0) else { throw .couldNotWriteJSON }
        return payload
    }

    func array<Element: WireWritable>(_ values: [Element]) throws(WireEncodingError) -> Node {
        let array = try require(yyjson_mut_arr(document))
        for value in values {
            let node = try value.writeWire(to: self)
            guard yyjson_mut_arr_append(array, node) else { throw .couldNotWriteJSON }
        }
        return array
    }

    func raw(_ value: JSONValue) throws(WireEncodingError) -> Node {
        try require(value.copy(into: document))
    }

    func string(_ value: String) throws(WireEncodingError) -> Node {
        let length = value.utf8.count
        return try require(value.withCString { yyjson_mut_strncpy(document, $0, length) })
    }

    func integer(_ value: Int) throws(WireEncodingError) -> Node {
        try require(yyjson_mut_sint(document, Swift.Int64(value)))
    }

    func number(_ value: Double) throws(WireEncodingError) -> Node {
        guard value.isFinite else { throw .nonFiniteNumber }
        return try require(yyjson_mut_real(document, value))
    }

    func boolean(_ value: Bool) throws(WireEncodingError) -> Node {
        try require(yyjson_mut_bool(document, value))
    }

    func null() throws(WireEncodingError) -> Node {
        try require(yyjson_mut_null(document))
    }
}

extension JSONValue: WireWritable {
    func writeWire(to writer: WireWriter) throws(WireEncodingError) -> WireWriter.Node { try writer.raw(self) }
}

extension String: WireWritable {
    func writeWire(to writer: WireWriter) throws(WireEncodingError) -> WireWriter.Node { try writer.string(self) }
}

extension Int: WireWritable {
    func writeWire(to writer: WireWriter) throws(WireEncodingError) -> WireWriter.Node { try writer.integer(self) }
}

extension Double: WireWritable {
    func writeWire(to writer: WireWriter) throws(WireEncodingError) -> WireWriter.Node { try writer.number(self) }
}

extension Bool: WireWritable {
    func writeWire(to writer: WireWriter) throws(WireEncodingError) -> WireWriter.Node { try writer.boolean(self) }
}

extension Swift.Array: WireWritable where Element: WireWritable {
    func writeWire(to writer: WireWriter) throws(WireEncodingError) -> WireWriter.Node { try writer.array(self) }
}

extension Swift.Optional: WireWritable where Wrapped: WireWritable {
    func writeWire(to writer: WireWriter) throws(WireEncodingError) -> WireWriter.Node {
        switch self {
        case .none: try writer.null()
        case .some(let value): try value.writeWire(to: writer)
        }
    }
}
