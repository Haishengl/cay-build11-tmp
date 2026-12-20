import Foundation


nonisolated enum JSONValue: Codable, Equatable, @unchecked Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Double.self) { self = .number(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        if let v = try? c.decode([JSONValue].self) { self = .array(v); return }
        if let v = try? c.decode([String: JSONValue].self) { self = .object(v); return }
        self = .null
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v):
            if v == v.rounded(), abs(v) < 1e15 { try c.encode(Int(v)) } else { try c.encode(v) }
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    

    static func from(_ any: Any?) -> JSONValue {
        guard let any else { return .null }
        if any is NSNull { return .null }
        if let v = any as? JSONValue { return v }
        if let v = any as? String { return .string(v) }
        
        
        
        
        
        
        if let v = any as? NSNumber {
            if CFGetTypeID(v) == CFBooleanGetTypeID() { return .bool(v.boolValue) }
            return .number(v.doubleValue)
        }
        if let v = any as? Bool { return .bool(v) }
        if let v = any as? Int { return .number(Double(v)) }
        if let v = any as? Double { return .number(v) }
        if let v = any as? [Any] { return .array(v.map { JSONValue.from($0) }) }
        if let v = any as? [String: Any] {
            var out: [String: JSONValue] = [:]
            for (k, val) in v { out[k] = JSONValue.from(val) }
            return .object(out)
        }
        return .string(String(describing: any))
    }

    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let v): return v
        case .number(let v): return v
        case .string(let v): return v
        case .array(let v): return v.map { $0.any }
        case .object(let v):
            var out: [String: Any] = [:]
            for (k, val) in v { out[k] = val.any }
            return out
        }
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let v) = self { return v }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let v) = self { return v }
        return nil
    }

    var stringValue: String? {
        switch self {
        case .string(let v): return v
        case .number(let v): return Self.formatNumber(v)
        case .bool(let v): return v ? "true" : "false"
        case .null: return nil
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .number(let v): return Int(v)
        case .string(let v): return Int(v)
        case .bool(let v): return v ? 1 : 0
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let v): return v
        case .string(let v): return Double(v)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let v): return v
        case .number(let v): return v != 0
        case .string(let v):
            let s = v.lowercased()
            if ["true", "1", "yes"].contains(s) { return true }
            if ["false", "0", "no", ""].contains(s) { return false }
            return nil
        default: return nil
        }
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var isEmptyValue: Bool {
        switch self {
        case .null: return true
        case .string(let v): return v.isEmpty
        case .array(let v): return v.isEmpty
        case .object(let v): return v.isEmpty
        default: return false
        }
    }

    
    var text: String {
        switch self {
        case .null: return ""
        case .string(let v): return v
        case .number(let v): return Self.formatNumber(v)
        case .bool(let v): return v ? "true" : "false"
        case .array(let v): return v.map { $0.text }.joined(separator: "\n")
        case .object(let v):
            return (try? Self.stringify(self)) ?? v.keys.sorted().joined(separator: ",")
        }
    }

    static func formatNumber(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(Int(v)) }
        return String(v)
    }

    static func stringify(_ value: JSONValue) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func parse(_ text: String) -> JSONValue? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
