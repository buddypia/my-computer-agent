import Foundation
import MCACore

/// System One on Google's Decisions API (`gemini-decision-2`).
///
/// The questions have the shape TypeSafe's have (`noul` / `choice`), so it stands behind
/// `TypeSafeEvaluating`. What differs is the envelope: the state goes in as `input` blocks
/// and the answer names no model. The API is on the Gemini Developer API (v1beta) only,
/// so a Vertex AI credential does not work here.
public struct GeminiDecisionClient: TypeSafeEvaluating {
    public enum ClientError: LocalizedError, Sendable {
        case missingApiKey
        case httpError(status: Int, message: String)
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .missingApiKey: return "No Gemini API key. Store one with `mca auth set gemini` or in Settings."
            case .httpError(let status, let message): return "Gemini Decisions returned HTTP \(status): \(message)"
            case .unreadable(let detail): return "Gemini Decisions sent an answer that could not be read: \(detail)"
            }
        }
    }

    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let model = "gemini-decision-2"
    static let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!

    private let apiKey: String?
    private let transport: Transport

    public init(apiKey: String?, transport: @escaping Transport = { try await URLSession.shared.data(for: $0) }) {
        self.apiKey = apiKey
        self.transport = transport
    }

    public static func configured(credentials: CredentialStore) -> GeminiDecisionClient {
        GeminiDecisionClient(apiKey: credentials.key(for: "gemini"))
    }

    public var hasKey: Bool { apiKey?.isEmpty == false }

    public var acceptsImages: Bool { true }

    public func evaluate(request: TypeSafeClient.EvaluationRequest) async throws -> TypeSafeClient.EvaluationResponse {
        guard let apiKey, !apiKey.isEmpty else { throw ClientError.missingApiKey }

        var urlRequest = URLRequest(url: Self.endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The engine has an answer of its own to fall back on, so a stalled call must not
        // hold the user's request for URLSession's minute. Measured on 2026-12-28: 0.5-0.8 s
        // for text, 1.6-5.5 s with a screenshot.
        urlRequest.timeoutInterval = (request.images?.isEmpty ?? true) ? 10 : 20
        urlRequest.httpBody = try Self.body(for: request)

        let (data, response) = try await transport(urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw ClientError.httpError(
                status: status, message: failure?.error.message ?? String(decoding: data.prefix(300), as: UTF8.self))
        }
        do {
            let answer = try JSONDecoder().decode(Answer.self, from: data)
            return TypeSafeClient.EvaluationResponse(
                model: Self.model, answers: answer.answers,
                usage: .init(inputTokens: answer.usage?.total_input_tokens, outputTokens: answer.usage?.total_output_tokens))
        } catch {
            throw ClientError.unreadable(error.localizedDescription)
        }
    }

    static func body(for request: TypeSafeClient.EvaluationRequest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // JSON goes in as text: as an object, its keys would be read as content blocks.
        let state = String(decoding: try encoder.encode(request.state), as: UTF8.self)
        let images = (request.images ?? []).compactMap(Block.init(dataURL:))
        return try encoder.encode(Body(
            model: model, input: images + [Block(type: "text", text: state)], questions: request.questions))
    }

    private struct Body: Encodable {
        let model: String
        let input: [Block]
        let questions: [String: TypeSafeClient.QuestionPayload]
    }

    private struct Block: Encodable {
        let type: String
        var text: String?
        var data: String?
        var mime_type: String?

        init(type: String, text: String) {
            self.type = type
            self.text = text
        }

        /// `data:image/jpeg;base64,…`, the form the engine's screenshot has.
        init?(dataURL: String) {
            guard dataURL.hasPrefix("data:"), let marker = dataURL.range(of: ";base64,") else { return nil }
            type = "image"
            mime_type = String(dataURL[..<marker.lowerBound].dropFirst("data:".count))
            data = String(dataURL[marker.upperBound...])
        }
    }

    private struct Answer: Decodable {
        struct Usage: Decodable {
            let total_input_tokens: Int?
            let total_output_tokens: Int?
        }

        let answers: [String: TypeSafeClient.AnswerPayload]
        let usage: Usage?
    }

    private struct Failure: Decodable {
        struct Detail: Decodable { let message: String }
        let error: Detail
    }
}
