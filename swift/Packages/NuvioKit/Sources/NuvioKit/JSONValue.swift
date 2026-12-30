import Foundation

/// Loose JSON. Addons, plugins and sync answers mix types in the same field,
/// so callers ask for what they want and get nil when it isn't there.
public enum JSONValue: Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(v): try c.encode(v)
        case let .number(v):
            if let whole = Int64(exactly: v) { try c.encode(whole) } else { try c.encode(v) }
        case let .string(v): try c.encode(v)
        case let .array(v): try c.encode(v)
        case let .object(v): try c.encode(v)
        }
    }

    public init?(data: Data) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        self = value
    }

    public init?(text: String) { self.init(data: Data(text.utf8)) }

    public var data: Data { (try? JSONEncoder().encode(self)) ?? Data("null".utf8) }
    public var json: String { String(decoding: data, as: UTF8.self) }

    public subscript(_ key: String) -> JSONValue? {
        guard case let .object(o) = self, let v = o[key], v != .null else { return nil }
        return v
    }

    public var array: [JSONValue]? { if case let .array(v) = self { v } else { nil } }
    public var object: [String: JSONValue]? { if case let .object(v) = self { v } else { nil } }
    /// A string, or a number written out. Nil when blank.
    public var text: String? {
        switch self {
        case let .string(v):
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case let .number(v): return Int64(exactly: v).map(String.init) ?? String(v)
        default: return nil
        }
    }
    public var double: Double? {
        switch self {
        case let .number(v): v
        case let .string(v): Double(v)
        default: nil
        }
    }
    public var int: Int? { double.flatMap { Int(exactly: $0.rounded()) } }
    public var bool: Bool? { if case let .bool(v) = self { v } else { nil } }
    public var texts: [String] { (array ?? []).compactMap(\.text) }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements) { $1 })
    }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }

    public static func optional(_ v: String?) -> JSONValue { v.map(JSONValue.string) ?? .null }
    public static func optional(_ v: Int?) -> JSONValue { v.map { .number(Double($0)) } ?? .null }
    public static func int(_ v: Int) -> JSONValue { .number(Double(v)) }
}
