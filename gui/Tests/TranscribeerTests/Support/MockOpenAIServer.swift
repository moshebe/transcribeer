import Foundation
import Network
import os

/// A small HTTP/1.1 server on 127.0.0.1 that answers like the OpenAI API.
///
/// Serves `POST /v1/audio/transcriptions` (cloud transcription) and
/// `POST /v1/chat/completions` with server-sent events (the summary LLM,
/// reached through the Ollama backend, which is OpenAI-compatible). The test
/// gives a handler that picks each response, and reads `requests` afterwards.
///
/// Each connection serves one request and then closes, so no keep-alive or
/// chunked-body handling is needed. Uses only the Network framework.
final class MockOpenAIServer: Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        /// UTF-8 text, or Latin-1 for a multipart body with binary audio in it.
        var bodyText: String {
            String(bytes: body, encoding: .utf8) ?? String(bytes: body, encoding: .isoLatin1) ?? ""
        }
    }

    struct Response: Sendable {
        var status: Int
        var contentType = "application/json"
        var body: Data
    }

    typealias Handler = @Sendable (Request) -> Response

    enum ServerError: Error {
        case notReady
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "MockOpenAIServer")
    private let handler: Handler
    private let received = OSAllocatedUnfairLock<[Request]>(initialState: [])

    /// Requests in the order they arrived.
    var requests: [Request] { received.withLock { $0 } }

    init(handler: @escaping Handler) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.handler = handler
    }

    /// Start listening. Returns the base URL, e.g. `http://127.0.0.1:54321`.
    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        let ready = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: nil)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ready.withLock { $0 = continuation }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    ready.withLock { $0.take() }?.resume()
                case let .failed(error):
                    ready.withLock { $0.take() }?.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        guard let port = listener.port?.rawValue, let url = URL(string: "http://127.0.0.1:\(port)") else {
            throw ServerError.notReady
        }
        return url
    }

    func stop() {
        listener.cancel()
    }

    // MARK: - HTTP

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                received.withLock { $0.append(request) }
                send(handler(request), on: connection)
            } else if done || error != nil {
                connection.cancel()
            } else {
                receive(on: connection, buffer: buffer)
            }
        }
    }

    /// A full request, or nil while the headers or body are still arriving.
    static func parse(_ buffer: Data) -> Request? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(bytes: buffer[..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = headers.first { $0.key.lowercased() == "content-length" }.flatMap { Int($0.value) } ?? 0
        let body = buffer[headerEnd.upperBound...]
        guard body.count >= length else { return nil }
        return Request(
            method: String(requestLine[0]),
            path: String(requestLine[1]),
            headers: headers,
            body: Data(body.prefix(length)),
        )
    }

    private func send(_ response: Response, on connection: NWConnection) {
        let head = [
            "HTTP/1.1 \(response.status) \(HTTPURLResponse.localizedString(forStatusCode: response.status))",
            "Content-Type: \(response.contentType)",
            "Content-Length: \(response.body.count)",
            "Connection: close",
            "", "",
        ].joined(separator: "\r\n")
        connection.send(content: Data(head.utf8) + response.body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

// MARK: - OpenAI response shapes

extension MockOpenAIServer.Response {
    /// `verbose_json` answer of `/v1/audio/transcriptions`.
    static func transcription(_ segments: [(start: Double, end: Double, text: String)]) -> Self {
        let payload: [String: Any] = [
            "text": segments.map(\.text).joined(separator: " "),
            "duration": segments.last?.end ?? 0,
            "segments": segments.map { ["start": $0.start, "end": $0.end, "text": $0.text] },
        ]
        return Self(status: 200, body: (try? JSONSerialization.data(withJSONObject: payload)) ?? Data())
    }

    /// Streamed `/v1/chat/completions` answer: one SSE event per word, then
    /// a usage event and `[DONE]`.
    static func chatStream(_ text: String, promptTokens: Int = 120, completionTokens: Int = 30) -> Self {
        var events: [[String: Any]] = text.split(separator: " ", omittingEmptySubsequences: false)
            .enumerated()
            .map { index, word in
                let content = index == 0 ? String(word) : " " + word
                return ["choices": [["index": 0, "delta": ["content": content]]]]
            }
        events.append(["choices": [["index": 0, "delta": [:], "finish_reason": "stop"]]])
        events.append([
            "choices": [],
            "usage": [
                "prompt_tokens": promptTokens,
                "completion_tokens": completionTokens,
                "total_tokens": promptTokens + completionTokens,
            ],
        ])
        var body = events.compactMap { event in
            (try? JSONSerialization.data(withJSONObject: event))
                .flatMap { String(bytes: $0, encoding: .utf8) }
                .map { "data: \($0)\n\n" }
        }.joined()
        body += "data: [DONE]\n\n"
        return Self(status: 200, contentType: "text/event-stream", body: Data(body.utf8))
    }

    static func error(_ status: Int) -> Self {
        Self(status: status, body: Data(#"{"error":{"message":"mock failure"}}"#.utf8))
    }
}
