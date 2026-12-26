import AppKit
import Testing
@testable import MCASensing

/// Presses no key: it only runs what the test says happens on ⌘V.
private final class PasteKey: EventSynthesizing, @unchecked Sendable {
    let onPress: @Sendable () -> Void
    init(_ onPress: @escaping @Sendable () -> Void) { self.onPress = onPress }

    var isSimulation: Bool { true }
    var isTrusted: Bool { true }
    func cursorPosition() throws -> CGPoint { .zero }
    func mouseMove(to point: CGPoint) throws {}
    func click(at point: CGPoint?, button: MouseButton, clickCount: Int) throws {}
    func drag(from start: CGPoint, to end: CGPoint) throws {}
    func scroll(deltaX: Int32, deltaY: Int32, at point: CGPoint?, targetPID: pid_t?) throws {}
    func typeText(_ text: String) throws {}
    func pressKey(_ key: String) throws { onPress() }
    func releaseAllHeldEvents() {}
}

/// On a private pasteboard of the test's own, never the user's clipboard.
@MainActor
@Suite struct TextPasterTests {
    private let name = NSPasteboard.Name("mca-test-\(UUID().uuidString)")
    private var pasteboard: NSPasteboard { NSPasteboard(name: name) }

    private func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private var copied: String? { pasteboard.string(forType: .string) }

    /// An app that reads the clipboard `delay` seconds after ⌘V.
    private func app(readsAfter delay: Double, beforeThat: @escaping @Sendable () -> Void = {}) -> (PasteKey, AsyncStream<String>) {
        let (reads, continuation) = AsyncStream.makeStream(of: String.self)
        let key = PasteKey { [name] in
            beforeThat()
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                continuation.yield(NSPasteboard(name: name).string(forType: .string) ?? "")
            }
        }
        return (key, reads)
    }

    private func isReturned(_ text: String) async -> Bool {
        for _ in 0..<500 {
            if copied == text { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// The app reads the clipboard when it gets to the ⌘V, which may be after the turn was
    /// interrupted. It must not find what the user had copied before.
    @Test func interruptingDoesNotPasteTheUsersClipboardInstead() async throws {
        defer { pasteboard.releaseGlobally() }
        copy("theirs")
        let (key, reads) = app(readsAfter: 0.05) { withUnsafeCurrentTask { $0?.cancel() } }
        let paster = TextPaster(synthesizer: key)
        let pasting = Task { try await paster.paste("ours", on: NSPasteboard(name: name), patience: .seconds(60), returningAfter: .milliseconds(200)) }
        await #expect(throws: CancellationError.self) { try await pasting.value }
        var iterator = reads.makeAsyncIterator()
        #expect(await iterator.next() == "ours")
        #expect(await isReturned("theirs"))
    }

    @Test func twoPastesInARowReturnWhatWasThereBeforeTheFirst() async throws {
        defer { pasteboard.releaseGlobally() }
        copy("theirs")
        let paster = TextPaster(synthesizer: app(readsAfter: 0).0)
        for text in ["one", "two"] {
            #expect(try await paster.paste(text, on: pasteboard, patience: .seconds(60), returningAfter: .milliseconds(300)) == .pasted)
        }
        #expect(await isReturned("theirs"))
    }

    @Test func whatTheUserCopiesMeanwhileStays() async throws {
        defer { pasteboard.releaseGlobally() }
        copy("theirs")
        let paster = TextPaster(synthesizer: app(readsAfter: 0).0)
        _ = try await paster.paste("ours", on: pasteboard, patience: .seconds(60), returningAfter: .seconds(60))
        copy("newer")
        paster.returnClipboard()
        #expect(copied == "newer")
    }

    @Test func textThatNothingAsksForWasNotEntered() async throws {
        defer { pasteboard.releaseGlobally() }
        copy("theirs")
        let paster = TextPaster(synthesizer: PasteKey {})
        #expect(try await paster.paste("ours", on: pasteboard, patience: .milliseconds(50), returningAfter: .milliseconds(10)) == .unread)
        #expect(await isReturned("theirs"))
    }
}
