import PlatformServices
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramUtils

enum StoryFrames {
    static func register(_ file: TelegramMediaFile, context: any AccountContextProtocol) -> FrameSourceRegistration? {
        register(file.fileId.id, tintable: takesTint(file), context: context, file: .single(file))
    }

    static func register(emoji id: Int64, context: any AccountContextProtocol) -> FrameSourceRegistration? {
        register(id, tintable: false, context: context, file: context.engine.stickers.resolveInlineStickers(fileIds: [id]) |> map { $0[id] })
    }

    private static func takesTint(_ file: TelegramMediaFile) -> Bool { file.paintToText || isDefaultStatusesPackId(file.emojiReference) }

    private static func register(_ id: Int64, tintable: Bool, context: any AccountContextProtocol, file: Signal<TelegramMediaFile?, NoError>) -> FrameSourceRegistration? {
        let engine = context.engine
        return FrameSource.shared?.register(FrameSourceDescriptor(contentId: "emoji/\(id)", tintable: tintable)) { deliver in
            let fetch = MetaDisposable()
            let bytes = file |> take(1) |> mapToSignal { file -> Signal<FrameSourceLoaded?, NoError> in
                guard let file, file.isAnimatedSticker else { return .single(nil) }
                fetch.set(engine.resources.fetch(reference: .standalone(resource: file.resource), userLocation: .other, userContentType: .sticker).start())
                return engine.resources.data(resource: EngineMediaResource(file.resource)) |> filter(\.isComplete) |> take(1) |> map {
                    $0.read().map { FrameSourceLoaded(data: $0, tintable: takesTint(file)) }
                }
            }
            let load = bytes.start(next: deliver)
            return { load.dispose(); fetch.dispose() }
        }
    }
}
