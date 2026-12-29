import InputDataUI
import FoundationUtils
import TelegramCore
import FeatureNavigation
import TelegramContext
import InlineStickerLayer
import TelegramMedia
import TelegramUtils
import LoomCore
import LoomUI

final class StoryInputReactionFrames {
    let reaction: MessageReaction.Reaction
    let value: Value
    private let frames: EmojiFrameRegistration?

    init?(_ reaction: MessageReaction.Reaction, serial: Int, state: StoryInteraction.State, context: any AccountContextProtocol, appear: Bool) {
        let heart = reaction == .defaultStoryLike
        switch reaction {
        case let .custom(fileId):
            frames = EmojiFrames.register(fileId: fileId, context: context)
        case .builtin:
            let animation = state.reactions?.reactions.first(where: { $0.value == reaction })
            guard heart || animation != nil else { return nil }
            frames = heart ? nil : animation.flatMap { EmojiFrames.register(file: (appear ? $0.activateAnimation : $0.selectAnimation)._parse(), context: context) }
        case .stars:
            return nil
        }
        self.reaction = reaction
        value = .record(["key": .string("\(serial)"), "frames": .string(frames?.key ?? ""), "heart": .bool(heart), "appear": .bool(appear)])
    }

    deinit { frames?.cancel() }
}

enum StoryInputReactionEffect {
    static func play(_ reaction: StoryReactionAction, in anchor: LoomPresentationHost, context: any AccountContextProtocol) {
        let icon: TelegramMediaFile
        let play: () -> Void
        switch reaction.item {
        case let .custom(fileId, file):
            guard let file else { return }
            icon = file
            play = { [weak anchor] in
                guard let anchor else { return }
                anchor.layer?.masksToBounds = false
                guard let player = FeatureSceneEffectsHooks.reactionSlot(frame: NSMakeSize(80, 80).bounds, context: context, fileId: fileId)?.view else {
                    return
                }
                player.frame = player.frame.size.centered(in: anchor.frame.size.bounds)
                anchor.addSubview(player)
            }
        case let .builtin(string):
            guard let available = context.reactions.available?.reactions.first(where: { $0.value.string.withoutColorizer == string.withoutColorizer }) else { return }
            icon = available.selectAnimation._parse()
            let effect = available.aroundAnimation?._parse()
            play = { [weak anchor] in
                guard let anchor, let effect else { return }
                anchor.layer?.masksToBounds = false
                let player = InlineStickerItemLayer(account: context.account, file: effect, size: NSMakeSize(80, 80), playPolicy: .playCount(1))
                player.isPlayable = true
                player.superview = anchor
                player.frame = player.frame.size.centered(in: anchor.frame.size.bounds)
                anchor.layer?.addSublayer(player)
                player.triggerOnState = (.finished, { [weak player] _ in
                    player?.removeFromSuperlayer()
                })
            }
        case .stars:
            return
        }

        guard let fromRect = reaction.fromRect, let window = context.hostWindow as? HandlerWindow else {
            play()
            return
        }
        let layer = InlineStickerItemLayer(account: context.account, file: icon, size: NSMakeSize(25, 25))
        let toRect = anchor.convert(anchor.frame.size.bounds, to: nil)
        let from = CGPoint(x: fromRect.midX, y: fromRect.midY)
        let to = CGPoint(x: toRect.midX, y: toRect.midY)
        _ = window.fly(layer, from: from, to: to) { _ in DispatchQueue.main.async { play() } }
    }
}
