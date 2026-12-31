import Foundation

/**
 Antworten von cs.ERP als freies JSON – wie in der Android-App (org.json). Der Server beschreibt viele Felder selbst
 (Datenblätter, Auswahllisten); feste Modelle würden bei jedem neuen Feld ein App-Update verlangen.
 JSON-null und fehlende Felder ergeben bei `str` „“.
 */
public enum JSON: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    public init(parsing data: Data) throws {
        self = try JSONDecoder().decode(JSON.self, from: data)
    }

    public init(parsing text: String) throws {
        try self.init(parsing: Data(text.utf8))
    }

    /// Kompakt, Schlüssel sortiert (gleiche Anfrage → gleicher Text, wichtig für den Idempotency-Key).
    public func data() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data("null".utf8)
    }

    public var text: String { String(decoding: data(), as: UTF8.self) }

    // MARK: Zugriff

    public subscript(key: String) -> JSON {
        get { if case .object(let o) = self { return o[key] ?? .null }; return .null }
        set {
            guard case .object(var o) = self else { return }
            o[key] = newValue
            self = .object(o)
        }
    }

    public var isNull: Bool { self == .null }
    public var keys: [String] { if case .object(let o) = self { return Array(o.keys) }; return [] }
    public func has(_ key: String) -> Bool { if case .object(let o) = self { return o[key] != nil }; return false }

    /// Text eines Felds; Zahlen und Wahrheitswerte als Text, null/fehlend → „“.
    public func str(_ key: String) -> String { self[key].stringValue }

    public var stringValue: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return ""
        }
    }

    public func int(_ key: String, _ fallback: Int = 0) -> Int {
        switch self[key] {
        case .number(let n): return Int(n)
        case .string(let s): return Int(s) ?? fallback
        case .bool(let b): return b ? 1 : 0
        default: return fallback
        }
    }

    /// null = fehlt oder keine Zahl
    public func dbl(_ key: String) -> Double? {
        switch self[key] {
        case .number(let n): return n
        case .string(let s): return Double(s)
        default: return nil
        }
    }

    public func bool(_ key: String, _ fallback: Bool = false) -> Bool {
        switch self[key] {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return s == "true" || s == "1"
        default: return fallback
        }
    }

    /// Unterobjekt oder nil
    public func obj(_ key: String) -> JSON? {
        if case .object = self[key] { return self[key] }
        return nil
    }

    /// Liste von Objekten (anderes wird übergangen)
    public func list(_ key: String) -> [JSON] { self[key].objects }

    public var objects: [JSON] {
        guard case .array(let a) = self else { return [] }
        return a.filter { if case .object = $0 { return true }; return false }
    }

    public var strings: [String] {
        guard case .array(let a) = self else { return [] }
        return a.map(\.stringValue)
    }

    /// Zeitpunkt (ISO 8601 mit Zeitzone)
    public func time(_ key: String) -> Date? { Time.parse(str(key)) }
}

extension JSON: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, b in b }))
    }
}

extension JSON: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n == n.rounded() && abs(n) < 1e15 { try c.encode(Int(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// Objekt aus Paaren; nil-Werte entfallen (wie `json(…)` in der Android-App).
public func json(_ pairs: (String, JSON?)...) -> JSON {
    var o: [String: JSON] = [:]
    for (k, v) in pairs { if let v { o[k] = v } }
    return .object(o)
}

public extension Optional where Wrapped == Double {
    var json: JSON? { map { .number($0) } }
}

/// Eintrag einer Auswahlliste
public struct JsonOption: Hashable, Sendable {
    public let value: String
    public let label: String
    public init(_ value: String, _ label: String) { self.value = value; self.label = label }
}

public extension JSON {
    func options(_ key: String = "options") -> [JsonOption] { list(key).map { JsonOption($0.str("value"), $0.str("label")) } }
}
