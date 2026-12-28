import LoomCore
import TelegramCore
import TelegramUtils

public enum ChatSendFailure {
    private static let document = ChatPresentationDocument("chat.send-failure")

    public static func spec(code: String?, peer: EnginePeer?, resend: Bool = false) -> LoomRecord? {
        let value = peer?._asPeer()
        var facts: [String: Value] = [
            "channel": .bool(value?.isChannel == true),
            "peer": .string(value?.compactDisplayTitle ?? ""),
        ]
        if let code {
            facts["code"] = .string(code)
            if let reason = sendMessageReasonForError(code) {
                facts["reason"] = .string("\(reason)")
            }
        }
        return document.record(resend ? "resend" : "classify", facts, slot: "failure")
    }
}
