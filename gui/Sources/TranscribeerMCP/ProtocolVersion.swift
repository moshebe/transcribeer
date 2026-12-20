import Foundation

/// MCP protocol versions this server speaks.
///
/// MCP has two eras (see the 2026-07-28 "Versioning and Compatibility" page):
/// - legacy (2025-11-25 and earlier): the client sends `initialize` once and
///   the version holds for the whole stdio process;
/// - modern (2026-07-28 and later): there is no handshake; every request
///   names its version in `_meta`, and the server must answer
///   `server/discover`.
/// This server supports both ("dual-era"), so every current client works.
enum ProtocolVersion {
    /// Versions a client can name in a request's `_meta`.
    static let modern = ["2026-07-28"]

    /// Versions a client can ask for in `initialize`, newest first.
    static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    /// The first legacy version with `structuredContent` in tool results.
    static let firstWithStructuredContent = "2025-06-18"

    /// `_meta` keys of the modern era.
    enum MetaKey {
        static let protocolVersion = "io.modelcontextprotocol/protocolVersion"
        static let clientCapabilities = "io.modelcontextprotocol/clientCapabilities"
        static let serverInfo = "io.modelcontextprotocol/serverInfo"
    }

    /// The `initialize` answer: the client's version when this server
    /// supports it, else the newest legacy version. A modern version can't be
    /// agreed through `initialize`, so it gets the newest legacy one too.
    static func negotiateLegacy(requested: String) -> String {
        legacy.contains(requested) ? requested : legacy[0]
    }

    /// Whether a tool result may carry `structuredContent`. Versions are
    /// dates, so string order is date order.
    static func supportsStructuredContent(_ version: String) -> Bool {
        version >= firstWithStructuredContent
    }
}
