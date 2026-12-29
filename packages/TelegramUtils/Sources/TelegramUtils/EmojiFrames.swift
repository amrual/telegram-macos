import Colors
import Foundation
import FoundationUtils
import LoomCore
import LoomUI
import PlatformServices
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramMediaResources
import TelegramTheme

public enum EmojiFramePlayback: Hashable, Sendable {
    case loop, loopRange(ClosedRange<Int32>), once, onceEnd, toEnd(from: Int32), toStart(from: Int32)
    case framesCount(Int32), onceToFrame(Int32), playCount(Int32), still

    public func mode(still: Bool = false) -> String {
        if still { return "still" }
        switch self {
        case .loop: return "loop"
        case let .loopRange(r): return "loop:from=\(r.lowerBound):to=\(r.upperBound)"
        case .once, .toStart: return "once:end=first"
        case .onceEnd: return "once:end=last"
        case let .toEnd(f): return "once:from=\(f):end=last"
        case let .onceToFrame(f): return "once:to=\(f):end=last"
        case let .framesCount(n): return n > 1 ? "once:to=\(n - 1):end=last" : "still"
        case let .playCount(n): return n > 0 ? "once:count=\(n):end=first" : "still"
        case .still: return "still"
        }
    }
}

public struct EmojiFrameEntry {
    public let fileId: Int64
    public let file: TelegramMediaFile?
    public let textColor, explicitColor: PlatformColor?
    public let mode: String

    public init(fileId: Int64, file: TelegramMediaFile? = nil, textColor: PlatformColor? = nil,
                explicitColor: PlatformColor? = nil, mode: String = "loop") {
        (self.fileId, self.file, self.textColor, self.explicitColor, self.mode) = (fileId, file, textColor, explicitColor, mode)
    }

    public init(file: TelegramMediaFile, textColor: PlatformColor? = nil, explicitColor: PlatformColor? = nil, mode: String = "loop") {
        self.init(fileId: file.fileId.id, file: file, textColor: textColor, explicitColor: explicitColor, mode: mode)
    }
}

public struct EmojiFrameRecord: Equatable {
    public let k, m: String
    public let c: String?
    public let p: Bool?
    public let x, y, w, h: Double

    public var loomValue: Value {
        var fields: [String: Value] = ["k": .string(k), "m": .string(m), "x": .double(x), "y": .double(y), "w": .double(w), "h": .double(h)]
        if let c { fields["c"] = .string(c) }
        if let p { fields["p"] = .bool(p) }
        return .record(fields)
    }
}

public struct EmojiFrameRegistration {
    public let registration: FrameSourceRegistration
    public let kind: FrameSourceKind
    public let tintable, placeholder: Bool
    public let tint: PlatformColor?
    public var key: String { registration.key }

    public func source(mode: String) -> String { "frames:\(key):\(mode)" }
    public func source(_ playback: EmojiFramePlayback, still: Bool = false) -> String { source(mode: playback.mode(still: still)) }
    public func cancel() { registration.cancel() }
}

public enum EmojiFrames {
    public static func contentId(for fileId: Int64) -> String { "emoji/\(fileId)" }

    public static func isTintable(_ file: TelegramMediaFile) -> Bool {
        file.paintToText || file.isCustomTemplateEmoji || isDefaultStatusesPackId(file.emojiReference)
    }

    public static func tintColor(for file: TelegramMediaFile?, textColor: PlatformColor?,
                                 explicit: PlatformColor? = nil, defaultStatusColor: PlatformColor? = nil) -> PlatformColor? {
        if let explicit { return explicit }
        guard let file else { return textColor }
        if isDefaultStatusesPackId(file.emojiReference) { return defaultStatusColor ?? theme.colors.accent }
        return file.paintToText || file.isCustomTemplateEmoji ? textColor : nil
    }

    public static func kind(for file: TelegramMediaFile?) -> FrameSourceKind? {
        guard let file else { return .lottie }
        return file.isAnimatedSticker ? .lottie : (file.isVideoSticker ? .videoWebm : nil)
    }

    public static func descriptor(fileId: Int64, file: TelegramMediaFile? = nil, tintable: Bool? = nil) -> FrameSourceDescriptor? {
        kind(for: file).map { FrameSourceDescriptor(kind: $0, contentId: contentId(for: fileId), tintable: tintable ?? file.map(isTintable) ?? false) }
    }

    public static func fitRect(dimensions: CGSize?, in rect: CGRect) -> CGRect {
        let target: CGSize = if let dims = dimensions, dims.width > 0, dims.height > 0 {
            dims.aspectFitted(rect.size)
        } else {
            CGSize(width: min(rect.width, rect.height), height: min(rect.width, rect.height))
        }
        return CGRect(x: rect.midX - target.width / 2, y: rect.midY - target.height / 2, width: target.width, height: target.height)
    }

    public static func fitRect(for file: TelegramMediaFile?, in rect: CGRect) -> CGRect {
        fitRect(dimensions: file?.dimensions?.size, in: rect)
    }

    public static func register(fileId: Int64? = nil, file: TelegramMediaFile? = nil, engine: TelegramEngine?,
                                textColor: PlatformColor? = nil, explicitColor: PlatformColor? = nil,
                                defaultStatusColor: PlatformColor? = nil, source: FrameSourceProviding? = nil,
                                resolveFile: ((Int64) -> Signal<TelegramMediaFile?, NoError>)? = nil) -> EmojiFrameRegistration? {
        guard let id = fileId ?? file?.fileId.id, let provider = source ?? FrameSource.shared else { return nil }
        let forcedTint = explicitColor != nil
        let tintable = forcedTint || (file.map(isTintable) ?? false)
        guard let descriptor = descriptor(fileId: id, file: file, tintable: tintable),
              let token = provider.register(descriptor, load: {
                  loadFrames(fileId: id, file: file, forcedTint: forcedTint, engine: engine, resolveFile: resolveFile, deliver: $0)
              }), isValidKey(token.key) else { return nil }
        let tint = tintColor(for: file, textColor: textColor, explicit: explicitColor, defaultStatusColor: defaultStatusColor)
        return EmojiFrameRegistration(registration: token, kind: descriptor.kind, tintable: tintable, placeholder: file == nil, tint: tint)
    }

    public static func register(fileId: Int64? = nil, file: TelegramMediaFile? = nil, context: any AccountContextProtocol,
                                textColor: PlatformColor? = nil, explicitColor: PlatformColor? = nil,
                                defaultStatusColor: PlatformColor? = nil, source: FrameSourceProviding? = nil,
                                resolveFile: ((Int64) -> Signal<TelegramMediaFile?, NoError>)? = nil) -> EmojiFrameRegistration? {
        register(fileId: fileId, file: file, engine: context.engine, textColor: textColor, explicitColor: explicitColor,
                 defaultStatusColor: defaultStatusColor, source: source, resolveFile: resolveFile)
    }

    public static func extractFrames(from layout: LoomHostTextLayout, context: (any AccountContextProtocol)?,
                                     registrations: inout [FrameSourceRegistration], seen: inout [FrameSourceDescriptor: FrameSourceRegistration],
                                     still override: Bool? = nil, source: FrameSourceProviding? = nil,
                                     resolveFile: ((Int64) -> Signal<TelegramMediaFile?, NoError>)? = nil,
                                     lookup: (String) -> EmojiFrameEntry?) -> (layout: LoomHostTextLayout, emojis: [Value]) {
        let still = override ?? ((context?.isLite(.emoji) ?? false) || Platform.current.accessibility.reduceMotion)
        return extractFrames(from: layout, engine: context?.engine, registrations: &registrations, seen: &seen,
                             still: still, source: source, resolveFile: resolveFile, lookup: lookup)
    }

    public static func extractFrames(from layout: LoomHostTextLayout, engine: TelegramEngine?,
                                     registrations: inout [FrameSourceRegistration], seen: inout [FrameSourceDescriptor: FrameSourceRegistration],
                                     still: Bool = false, source: FrameSourceProviding? = nil,
                                     resolveFile: ((Int64) -> Signal<TelegramMediaFile?, NoError>)? = nil,
                                     lookup: (String) -> EmojiFrameEntry?) -> (layout: LoomHostTextLayout, emojis: [Value]) {
        guard !layout.emojis.isEmpty, let provider = source ?? FrameSource.shared else { return (layout, []) }
        var remaining: [(range: NSRange, id: String, rect: CGRect)] = []
        var placed: [Value] = []
        for item in layout.emojis {
            guard let entry = lookup(item.id) else {
                remaining.append(item)
                continue
            }
            if layout.spoilers.contains(where: { $0.rect.intersects(CGRect(x: item.rect.midX, y: item.rect.midY, width: 1, height: 1)) }) {
                continue
            }
            let forcedTint = entry.explicitColor != nil
            let tintable = forcedTint || (entry.file.map(isTintable) ?? false)
            guard let descriptor = descriptor(fileId: entry.fileId, file: entry.file, tintable: tintable) else {
                remaining.append(item)
                continue
            }
            let token: FrameSourceRegistration
            if let existing = seen[descriptor] {
                token = existing
            } else if let created = provider.register(descriptor, load: {
                loadFrames(fileId: entry.fileId, file: entry.file, forcedTint: forcedTint, engine: engine, resolveFile: resolveFile, deliver: $0)
            }), isValidKey(created.key) {
                seen[descriptor] = created
                registrations.append(created)
                token = created
            } else {
                remaining.append(item)
                continue
            }
            let rect = fitRect(for: entry.file, in: item.rect)
            let tint = tintColor(for: entry.file, textColor: entry.textColor, explicit: entry.explicitColor)
            placed.append(EmojiFrameRecord(k: token.key, m: still ? "still" : entry.mode, c: tint?.loomSRGBHex(uppercase: false),
                                           p: entry.file == nil ? true : nil, x: rect.minX, y: rect.minY, w: rect.width, h: rect.height).loomValue)
        }
        return (remaining.count == layout.emojis.count ? layout : layout.withEmojis(remaining), placed)
    }

    private static func isValidKey(_ key: String) -> Bool { !key.isEmpty && key.utf8.count <= 4096 && !key.contains(":") }

    package static func loadResolved<T>(
        file: TelegramMediaFile? = nil,
        resolve: () -> Signal<TelegramMediaFile?, NoError>,
        fetch: @escaping (TelegramMediaFile, DisposableSet) -> Signal<T, NoError>?,
        decode: @escaping (TelegramMediaFile, T) -> FrameSourceLoaded?,
        deliver: @escaping (FrameSourceLoaded?) -> Void
    ) -> () -> Void {
        let finished = Atomic(value: false)
        func reply(_ loaded: FrameSourceLoaded?) {
            if !finished.swap(true) { deliver(loaded) }
        }
        let group = DisposableSet()
        func startFetch(_ resolved: TelegramMediaFile) {
            guard let data = fetch(resolved, group) else {
                reply(nil)
                return
            }
            group.add((data |> take(1) |> deliverOn(resourcesQueue)).start(next: {
                reply(decode(resolved, $0))
            }, completed: {
                reply(nil)
            }))
        }
        if let file {
            startFetch(file)
        } else {
            let isFetching = Atomic(value: false)
            group.add((resolve() |> take(1) |> deliverOn(resourcesQueue)).start(next: {
                guard let resolved = $0 else { return }
                _ = isFetching.swap(true)
                startFetch(resolved)
            }, completed: {
                if !isFetching.with({ $0 }) { reply(nil) }
            }))
        }
        return {
            _ = finished.swap(true)
            group.dispose()
        }
    }

    private static func loadFrames(fileId: Int64, file: TelegramMediaFile?, forcedTint: Bool, engine: TelegramEngine?,
                                   resolveFile: ((Int64) -> Signal<TelegramMediaFile?, NoError>)?,
                                   deliver: @escaping (FrameSourceLoaded?) -> Void) -> (() -> Void)? {
        guard let engine else {
            deliver(nil)
            return nil
        }
        return loadResolved(
            file: file,
            resolve: { resolveFile?(fileId) ?? (engine.stickers.resolveInlineStickers(fileIds: [fileId]) |> map { $0[fileId] }) },
            fetch: { file, group -> Signal<EngineMediaResource.ResourceData, NoError>? in
                guard kind(for: file) != nil else { return nil }
                if let bundle = file.resource as? LocalBundleResource {
                    return LocalBundleResources.data(name: bundle.name, ext: bundle.ext) |> map { EngineMediaResource.ResourceData($0) } |> runOn(resourcesQueue) |> filter(\.isComplete)
                }
                let reference = file.packFileReference
                group.add(engine.resources.fetch(reference: reference.stickerResourceReference(file.resource),
                                                 userLocation: reference.userLocation, userContentType: reference.userContentType).start())
                return engine.resources.data(resource: EngineMediaResource(file.resource)) |> filter(\.isComplete)
            },
            decode: { file, data in
                let tintable = forcedTint || isTintable(file)
                return data.read().map { FrameSourceLoaded(data: $0, tintable: tintable) }
            },
            deliver: deliver
        )
    }
}
