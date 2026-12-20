import Foundation

/// JSON-RPC 2.0 building blocks. Messages are `[String: Any]` from
/// `JSONSerialization`; this file keeps the type checks in one place.
enum JSONRPC {
    typealias Object = [String: Any]

    /// JSON-RPC and MCP error codes this server sends.
    enum ErrorCode: Int {
        case parseError = -32_700
        case invalidRequest = -32_600
        case methodNotFound = -32_601
        case invalidParams = -32_602
        case internalError = -32_603
        /// MCP `UnsupportedProtocolVersionError` (2026-07-28).
        case unsupportedProtocolVersion = -32_022
    }

    /// A request that fails with a JSON-RPC error response.
    struct Failure: Error {
        let code: ErrorCode
        let message: String
        var data: Any?

        init(_ code: ErrorCode, _ message: String, data: Any? = nil) {
            self.code = code
            self.message = message
            self.data = data
        }
    }

    static func response(id: Any, result: Object) -> Object {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    /// `id` is `NSNull()` when the request id could not be read.
    static func response(id: Any, failure: Failure) -> Object {
        var error: Object = ["code": failure.code.rawValue, "message": failure.message]
        if let data = failure.data { error["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": error]
    }

    // MARK: - Encoding

    /// One JSON value on one line. Compact output never contains a raw
    /// newline: newlines in strings are escaped.
    static func encodeLine(_ value: Any) -> String? {
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: options)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(_ line: String) -> Any? {
        guard let data = line.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    // MARK: - Value checks

    static func isBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// A request id: a string or a number. `null` and booleans are not ids.
    static func isValidID(_ value: Any) -> Bool {
        value is String || (value is NSNumber && !isBool(value))
    }
}
