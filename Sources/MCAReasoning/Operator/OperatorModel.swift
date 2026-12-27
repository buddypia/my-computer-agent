import Foundation
import MCACore

/// One entry of the operator's conversation.
///
/// Its own type rather than ``TranscriptEntry`` because a tool result here carries
/// a picture: the screen after the input is the answer to the input.
public enum OperatorItem: Sendable, Equatable {
    case user(String, picture: Data?)
    case assistant(String)
    case toolCall(ToolCall)
    case toolResult(callID: String, name: String, text: String, picture: Data?)

    public static let omittedPicture = "[older screenshot omitted]"

    var hasPicture: Bool {
        switch self {
        case .user(_, let picture), .toolResult(_, _, _, let picture): picture != nil
        default: false
        }
    }

    private var withoutPicture: OperatorItem {
        guard hasPicture else { return self }
        return switch self {
        case .user(let text, _): .user("\(text)\n\(Self.omittedPicture)", picture: nil)
        case .toolResult(let id, let name, let text, _):
            .toolResult(callID: id, name: name, text: "\(text)\n\(Self.omittedPicture)", picture: nil)
        default: self
        }
    }

    /// The conversation with all but the newest pictures replaced by a note.
    ///
    /// Requests carry one. Measured on eight desktop tasks: as many solved as with every
    /// picture kept, half the input tokens, and no step slowed down by a growing request.
    static func keepingNewestPictures(_ items: [OperatorItem], count: Int = 1) -> [OperatorItem] {
        let kept = Set(items.indices.filter { items[$0].hasPicture }.suffix(count))
        return items.indices.map { kept.contains($0) ? items[$0] : items[$0].withoutPicture }
    }
}

/// Which of the two models an answer is worth.
public enum OperatorEffort: Sendable, Equatable {
    /// A few words somebody is waiting for in a conversation.
    case quick
    /// Every step on the screen, and whatever nobody is waiting for. On ten tasks in a made-up
    /// office app, three times each, the quick model took 0.65 s less for a step and got four of
    /// the thirty wrong; this one got none wrong.
    case careful
}

public struct OperatorRequest: Sendable, Equatable {
    public var effort: OperatorEffort
    public var instructions: String
    public var tools: [ToolDefinition]
    /// The answer has to be a call to one of ``tools``: how a structured answer is asked for.
    public var mustCallTool: Bool
    public var items: [OperatorItem]

    public init(
        effort: OperatorEffort = .quick, instructions: String, tools: [ToolDefinition], mustCallTool: Bool = false,
        items: [OperatorItem]
    ) {
        self.effort = effort
        self.instructions = instructions
        self.tools = tools
        self.mustCallTool = mustCallTool
        self.items = items
    }
}

public enum OperatorModelEvent: Sendable, Equatable {
    case text(String)
    case toolCall(ToolCall)
    case usage(TokenUsage)
}

/// Why the operator cannot work, in terms of what the user can do about it.
public enum OperatorFailure: Error, Sendable, Equatable {
    case noKey
    case badKey
    case outOfCredit
    case offline(String)
    case screenUnavailable(String)
    case inputUnavailable
    /// The step limit was reached.
    case tooLong
    case other(String)

    init(_ error: LanguageModelError) {
        self = switch error {
        case .missingCredentials: .noKey
        case .http(401, _), .http(403, _): .badKey
        // Google's answer to a key that does not exist.
        case .http(400, let body) where body.contains("API_KEY_INVALID"): .badKey
        case .http(402, _): .outOfCredit
        case .transport(let message): .offline(message)
        case .http(let status, let body):
            // Every provider puts its sentence there. The rest is for programs.
            .other(parseJSONObject(body)?.object("error")?.string("message").map { "\($0) (HTTP \(status))" } ?? error.description)
        default: .other(error.description)
        }
    }
}

/// A model that can operate a screen.
public protocol OperatorModel: Sendable {
    /// How this model names points on a picture.
    var coordinates: OperatorCoordinateSpace { get }
    /// Hands over what is already known while the user is still talking, so that the
    /// request itself is short. Best effort: a failure only costs the head start.
    func prepare(_ request: OperatorRequest) async
    /// Cancelling the stream's consumer abandons the response.
    func respond(to request: OperatorRequest) -> AsyncThrowingStream<OperatorModelEvent, any Error>
    /// A short answer from the web, with its sources.
    func search(_ query: String) async throws -> String
    func close() async
}
