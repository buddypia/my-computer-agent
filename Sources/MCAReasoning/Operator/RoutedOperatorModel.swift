import Foundation
import MCACore

/// The operator on whichever vision model the user has a key for.
///
/// For people with neither a Gemini nor an OpenAI key, which have clients of their own, and
/// for models older than those clients. It works the same way with less: no head start, no
/// forced structured answers and no web search.
public struct RoutedOperatorModel: OperatorModel {
    private let reference: ModelRef
    private let executor: any LanguageModelExecuting

    /// The first route for screen understanding that has a key, if any.
    public init?(router: ModelRouter) {
        for reference in router.usableChain(for: .vision) {
            guard let executor = try? router.executor(for: reference),
                  executor.capabilities.isSuperset(of: [.vision, .toolCalling]) else { continue }
            self.reference = reference
            self.executor = executor
            return
        }
        return nil
    }

    init(reference: ModelRef, executor: any LanguageModelExecuting) {
        self.reference = reference
        self.executor = executor
    }

    public var provider: String { reference.provider }

    public var coordinates: OperatorCoordinateSpace {
        reference.provider == "gemini" ? .normalized1000 : .pixels
    }

    public func prepare(_ request: OperatorRequest) async {}

    public func respond(to request: OperatorRequest) -> AsyncThrowingStream<OperatorModelEvent, any Error> {
        let generation = GenerationRequest(
            transcript: [.instructions(request.instructions)]
                + OperatorItem.keepingNewestPictures(request.items).flatMap(Self.entries),
            tools: request.tools,
            // There is one model here, and somebody waits for each step it takes.
            options: GenerationOptions(maximumResponseTokens: 2048, reasoningLevel: .low))
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await executor.respond(to: generation, streamingInto: GenerationChannel { event in
                        switch event {
                        case .text(let delta): continuation.yield(.text(delta))
                        case .toolCall(let call): continuation.yield(.toolCall(call))
                        case .usage(let usage): continuation.yield(.usage(usage))
                        case .metadata, .reasoning, .finished: break
                        }
                    })
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func search(_ query: String) async throws -> String {
        throw OperatorFailure.other("Web search needs a Gemini or an OpenAI key.")
    }

    public func close() async {}

    /// A tool output has no room for a picture here, so the screen follows it as a message.
    private static func entries(_ item: OperatorItem) -> [TranscriptEntry] {
        func prompt(_ text: String, _ picture: Data?) -> TranscriptEntry {
            .prompt(Prompt(text: text, images: picture.map { [ImageAttachment(data: $0, mimeType: "image/jpeg")] } ?? []))
        }
        return switch item {
        case .user(let text, let picture): [prompt(text, picture)]
        case .assistant(let text): [.response(text)]
        case .toolCall(let call): [.toolCalls([call])]
        case .toolResult(let id, let name, let text, let picture):
            [.toolOutput(ToolOutput(callID: id, name: name, content: text))]
                + (picture.map { [prompt("[current screen]", $0)] } ?? [])
        }
    }
}
