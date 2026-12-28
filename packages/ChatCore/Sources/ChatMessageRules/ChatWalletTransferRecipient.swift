import TelegramCore

public enum ChatWalletSendRecipient {
    case peer(TelegramUser)
    case address(String)
}

public func chatWalletTransferRecipient(chatPeer: EnginePeer?, accountPeerId: EnginePeer.Id, peerAddress: String, normalizeAddress: (String) -> String?) -> ChatWalletSendRecipient? {
    guard case let .user(user)? = chatPeer, user.id.namespace == Namespaces.Peer.CloudUser else {
        return nil
    }
    if user.id.isTelegramNotifications {
        return normalizeAddress(peerAddress).map(ChatWalletSendRecipient.address)
    }
    let peer = EnginePeer(user)
    guard user.id != accountPeerId, !peer.isService, !peer.isDeleted, user.botInfo == nil, !user.flags.contains(.isSupport) else {
        return nil
    }
    return .peer(user)
}
