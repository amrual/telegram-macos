import XCTest
import Postbox
import TelegramCore
import ChatHistoryModel

final class ChatSuggestPostEditExitTests: XCTestCase {
    private let post = Message(stableId: 1, stableVersion: 0, id: MessageId(peerId: PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(5)), namespace: Namespaces.Message.Cloud, id: 10), globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 0, flags: [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: "Post", attributes: [], media: [], peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])

    private func leavingEdit(_ mode: ChatInterfaceState.ChannelSuggestPost.Mode) -> ChatInterfaceState {
        ChatInterfaceState().withEditMessage(post)
            .withUpdatedSuggestPost(.init(amount: nil, date: 100, mode: mode)).withoutEditMessage()
    }

    func testCancellingAnEditOfASuggestedPostLeavesSuggestMode() {
        for mode in [.suggest(post.id), .edit(post.id)] as [ChatInterfaceState.ChannelSuggestPost.Mode] {
            let state = leavingEdit(mode)
            XCTAssertNil(state.editState)
            XCTAssertNil(state.suggestPost)
        }
    }

    func testLeavingEditKeepsANewSuggestedPostDraft() {
        let state = leavingEdit(.new)
        XCTAssertNil(state.editState)
        XCTAssertEqual(state.suggestPost?.mode, .new)
        XCTAssertEqual(state.suggestPost?.date, 100)
    }
}
