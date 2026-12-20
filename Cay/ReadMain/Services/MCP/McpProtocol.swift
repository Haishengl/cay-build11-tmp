import Foundation

// MARK: - Generic Sendable JSON Value for MCP JSON-RPC 2.0

nonisolated enum McpJsonValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([McpJsonValue])
    case object([String: McpJsonValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? c.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? c.decode(Double.self) {
            self = .double(d)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([McpJsonValue].self) {
            self = .array(a)
        } else if let o = try? c.decode([String: McpJsonValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .double(let d): return Int(d)
        case .string(let s): return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .string(let s):
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        default: return nil
        }
    }

    var objectValue: [String: McpJsonValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    var arrayValue: [McpJsonValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    subscript(key: String) -> McpJsonValue? {
        objectValue?[key]
    }

    static func fromAny(_ any: Any?) -> McpJsonValue {
        guard let any, !(any is NSNull) else { return .null }
        if let v = any as? McpJsonValue { return v }
        if let s = any as? String { return .string(s) }
        if let num = any as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            if floor(num.doubleValue) == num.doubleValue && num.doubleValue >= Double(Int64.min) && num.doubleValue <= Double(Int64.max) {
                return .int(num.int64Value)
            }
            return .double(num.doubleValue)
        }
        if let arr = any as? [Any] { return .array(arr.map(fromAny)) }
        if let dict = any as? [String: Any] { return .object(dict.mapValues(fromAny)) }
        return .string(String(describing: any))
    }

    func prettyJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

// MARK: - JSON-RPC 2.0 & MCP Envelopes

nonisolated struct McpRpcRequest: Decodable, Sendable {
    let jsonrpc: String?
    let id: McpJsonValue?
    let method: String
    let params: McpJsonValue?
}

nonisolated struct McpRpcError: Encodable, Sendable {
    let code: Int
    let message: String
    let data: McpJsonValue?

    init(code: Int, message: String, data: McpJsonValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

nonisolated struct McpRpcResponse: Encodable, Sendable {
    let jsonrpc: String = "2.0"
    let id: McpJsonValue
    let result: McpJsonValue?
    let error: McpRpcError?

    static func success(id: McpJsonValue, result: McpJsonValue) -> McpRpcResponse {
        McpRpcResponse(id: id, result: result, error: nil)
    }

    static func failure(id: McpJsonValue, code: Int, message: String, data: McpJsonValue? = nil) -> McpRpcResponse {
        McpRpcResponse(id: id, result: nil, error: McpRpcError(code: code, message: message, data: data))
    }
}

// MARK: - MCP Descriptor & Tool Result Helpers

nonisolated struct McpToolDescriptor: Sendable {
    let name: String
    let description: String
    let inputSchema: McpJsonValue

    func toJsonValue() -> McpJsonValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema
        ])
    }
}

nonisolated struct McpResourceDescriptor: Sendable {
    let uri: String
    let name: String
    let description: String
    let mimeType: String

    func toJsonValue() -> McpJsonValue {
        .object([
            "uri": .string(uri),
            "name": .string(name),
            "description": .string(description),
            "mimeType": .string(mimeType)
        ])
    }
}

nonisolated enum McpToolOutput {
    static func text(_ text: String, isError: Bool = false) -> McpJsonValue {
        .object([
            "content": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(text)
                ])
            ]),
            "isError": .bool(isError)
        ])
    }

    static func json(_ payload: McpJsonValue, isError: Bool = false) -> McpJsonValue {
        text(payload.prettyJSONString(), isError: isError)
    }

    static func error(_ message: String) -> McpJsonValue {
        text(message, isError: true)
    }
}

nonisolated enum McpSchema {
    static func object(
        properties: [String: McpJsonValue],
        required: [String] = []
    ) -> McpJsonValue {
        var dict: [String: McpJsonValue] = [
            "type": .string("object"),
            "properties": .object(properties)
        ]
        if !required.isEmpty {
            dict["required"] = .array(required.map { .string($0) })
        }
        return .object(dict)
    }

    static func string(_ description: String, enumValues: [String]? = nil) -> McpJsonValue {
        var dict: [String: McpJsonValue] = [
            "type": .string("string"),
            "description": .string(description)
        ]
        if let enumValues {
            dict["enum"] = .array(enumValues.map { .string($0) })
        }
        return .object(dict)
    }

    static func integer(_ description: String) -> McpJsonValue {
        .object(["type": .string("integer"), "description": .string(description)])
    }

    static func boolean(_ description: String) -> McpJsonValue {
        .object(["type": .string("boolean"), "description": .string(description)])
    }
}
