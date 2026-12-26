import Foundation
import Testing
@testable import MCAReasoning

@Suite struct OperatorItemTests {
    private let old = Data("old".utf8), new = Data("new".utf8)

    @Test func onlyTheNewestPictureIsKept() {
        let call = ToolCall(id: "1", name: "click", arguments: Data("{}".utf8))
        let items: [OperatorItem] = [
            .user("do it", picture: old), .toolCall(call),
            .toolResult(callID: "1", name: "click", text: "Clicked.", picture: old),
            .assistant("ok"), .toolResult(callID: "2", name: "click", text: "Again.", picture: new),
            .user("thanks", picture: nil),
        ]
        let note = OperatorItem.omittedPicture
        #expect(OperatorItem.keepingNewestPictures(items) == [
            .user("do it\n\(note)", picture: nil), .toolCall(call),
            .toolResult(callID: "1", name: "click", text: "Clicked.\n\(note)", picture: nil),
            items[3], items[4], items[5],
        ])
    }

    @Test func trimmingTwiceAddsNoSecondNote() {
        let items: [OperatorItem] = [.user("a", picture: old), .user("b", picture: new)]
        let once = OperatorItem.keepingNewestPictures(items)
        #expect(OperatorItem.keepingNewestPictures(once) == once)
    }

    @Test func theCountIsHonoured() {
        let items: [OperatorItem] = [.user("a", picture: old), .user("b", picture: new)]
        #expect(OperatorItem.keepingNewestPictures(items, count: 2) == items)
        #expect(OperatorItem.keepingNewestPictures(items, count: 0).allSatisfy { !$0.hasPicture })
    }
}
