import Foundation
import LottieRenderCore
import PlatformServices

public typealias LottieRenderOptions = LottieRenderCore.LottieRenderOptions

public final class LottieRenderPool {
    private static let installLock = NSLock()
    private static var installed: LottieRenderPool?
    public let client: LottieIsolatedClient, frameSource: LottieFrameSource
    public static var shared: LottieRenderPool? { installLock.withLock { installed } }

    package init(client: LottieIsolatedClient) { (self.client, self.frameSource) = (client, LottieFrameSource(client: client)) }

    @discardableResult
    public static func install(log: ((String) -> Void)? = nil) -> LottieRenderPool {
        installLock.withLock {
            let pool = installed ?? LottieRenderPool(client: LottieIsolatedClient())
            if let log { pool.client.log = log }
            installed = pool
            if FrameSource.shared == nil { FrameSource.install(pool.frameSource) }
            return pool
        }
    }

    public func prewarm() {
        client.warmUp { [client] result in
            if case let .failure(error) = result { client.log?("the lottie service did not start: \(error)") }
            #if DEBUG
            client.bootstrapStatus { if case let .success(status) = $0 { client.log?("the lottie service reports bootstrap status \(String(decoding: status, as: UTF8.self))") } }
            #endif
        }
    }
}

private final class SyncHub: FrameSourceSink {
    private final class Box<T> {
        private let lock = NSLock(), ready = DispatchSemaphore(value: 0)
        private var value: T?
        func finish(_ v: T) {
            if lock.withLock({ () -> Bool in
                guard value == nil else { return false }
                value = v
                return true
            }) { ready.signal() }
        }
        func wait(_ timeout: TimeInterval) -> T? {
            _ = ready.wait(timeout: .now() + max(0, timeout))
            return lock.withLock { value }
        }
    }

    static let shared = SyncHub()
    private let lock = NSLock()
    private var nextID: UInt64 = 0, opens: [String: [Box<Result<FrameSourceInfo, FrameSourceFailure>>]] = [:], framesMap: [UInt64: Box<Result<FrameSourcePixels, FrameSourceFailure>>] = [:]

    func open(_ source: FrameSourceProviding, descriptor: FrameSourceDescriptor, data: Data, timeout: TimeInterval) -> Result<(FrameSourceRegistration, FrameSourceInfo), FrameSourceFailure> {
        source.attach(self)
        guard let reg = source.register(descriptor, load: { done in
            done(FrameSourceLoaded(data: data))
            return nil
        }) else { return .failure(.invalidRequest) }
        let box = Box<Result<FrameSourceInfo, FrameSourceFailure>>()
        lock.withLock { opens[reg.key, default: []].append(box) }
        source.open(reg.key)
        guard let outcome = box.wait(timeout) else {
            lock.withLock { opens[reg.key]?.removeAll { $0 === box } }
            source.close(reg.key)
            return .failure(.helperLost)
        }
        if case let .success(info) = outcome { return .success((reg, info)) }
        source.close(reg.key)
        return outcome.map { (reg, $0) }
    }

    func frames(_ source: FrameSourceProviding, key: String, first: Int, count: Int, step: Int, width: Int32, height: Int32, cache: Bool, deferStore: Bool, timeout: TimeInterval) -> Result<FrameSourcePixels, FrameSourceFailure> {
        let box = Box<Result<FrameSourcePixels, FrameSourceFailure>>()
        let id = lock.withLock { () -> UInt64 in
            nextID += 1
            let req = (UInt64(1) << 63) | nextID
            framesMap[req] = box
            return req
        }
        if let direct = source as? LottieFrameSource {
            direct.frames(id, key: key, first: first, count: count, step: step, width: width, height: height, cache: cache, deferStore: deferStore)
        } else {
            source.frames(id, key: key, first: first, count: count, step: step, width: width, height: height, cache: cache)
        }
        guard let result = box.wait(timeout) else {
            lock.withLock { _ = framesMap.removeValue(forKey: id) }
            return .failure(.helperLost)
        }
        return result
    }

    func opened(_ key: String, info: FrameSourceInfo) { lock.withLock { opens.removeValue(forKey: key) ?? [] }.forEach { $0.finish(.success(info)) } }
    func openFailed(_ key: String, reason: FrameSourceFailure) { lock.withLock { opens.removeValue(forKey: key) ?? [] }.forEach { $0.finish(.failure(reason)) } }
    func frames(_ request: UInt64, pixels: FrameSourcePixels) { lock.withLock { framesMap.removeValue(forKey: request) }?.finish(.success(pixels)) }
    func framesFailed(_ request: UInt64, reason: FrameSourceFailure) { lock.withLock { framesMap.removeValue(forKey: request) }?.finish(.failure(reason)) }
}

public final class LottieFrameSourceSession {
    private struct Batch { let first: Int32, count: Int32, step: Int32, width: Int32, height: Int32, pixels: FrameSourcePixels }

    private let source: FrameSourceProviding, data: Data, cache: Bool, lock = NSLock()
    private var descriptor: FrameSourceDescriptor, reg: FrameSourceRegistration?, batch: Batch?, lastFrame: Int32?, strideStep: Int32 = 0, failed = false
    public let info: FrameSourceInfo

    public init?(source: FrameSourceProviding, descriptor: FrameSourceDescriptor, data: Data, cache: Bool = false, timeout: TimeInterval = 5, allowMainThread: Bool = false) {
        guard allowMainThread || !Thread.isMainThread, !data.isEmpty,
              case let .success((reg, info)) = SyncHub.shared.open(source, descriptor: descriptor, data: data, timeout: timeout) else { return nil }
        (self.source, self.data, self.cache, self.descriptor, self.reg, self.info) = (source, data, cache, descriptor, reg, info)
    }

    deinit { if let key = reg?.key { source.close(key) } }

    public var hasTerminalFailure: Bool { lock.withLock { failed } }
    public func startFrame() -> Int32 { 0 }
    public func endFrame() -> Int32 { Int32(info.frames ?? 0) }
    public func fps() -> Int32 { info.rate }
    public func park() { if let key = lock.withLock({ reg?.key }) { source.park(key) } }

    public func setColor(keyPath: String, red: Double, green: Double, blue: Double) {
        guard !keyPath.isEmpty else { return }
        let old = lock.withLock { () -> String? in
            let list = descriptor.keyPathColors.filter { $0.keyPath != keyPath } + [FrameSourceKeyPathColor(keyPath: keyPath, color: FrameSourceColor(red: red, green: green, blue: blue))]
            descriptor = FrameSourceDescriptor(kind: descriptor.kind, contentId: descriptor.contentId, tintable: descriptor.tintable,
                                               fitzModifier: descriptor.fitzModifier, baseColor: descriptor.baseColor, keyPathColors: list, mirror: descriptor.mirror)
            batch = nil
            defer { reg = nil }
            return reg?.key
        }
        if let old { source.close(old) }
    }

    public func render(frame index: Int32, pixels: inout [UInt8], width: Int32, height: Int32, bytesPerRow: Int32, timeout: TimeInterval = 5) -> Bool {
        guard index >= 0, index < endFrame(), width > 0, height > 0, bytesPerRow >= width * 4, bytesPerRow % 4 == 0,
              Int(height) * Int(bytesPerRow) <= pixels.count else { return false }
        let (cached, offset, step, currentKey, desc) = lock.withLock { () -> (FrameSourcePixels?, Int, Int32, String?, FrameSourceDescriptor) in
            if let last = lastFrame, index > last, index - last <= 2 { strideStep = index - last }
            lastFrame = index
            if let b = batch, b.width == width, b.height == height, index >= b.first, (index - b.first) % b.step == 0 {
                let slot = Int((index - b.first) / b.step)
                if slot < Int(b.count) { return (b.pixels, slot, strideStep, reg?.key, descriptor) }
            }
            return (nil, 0, strideStep, reg?.key, descriptor)
        }
        if let cached { return Self.copy(from: cached, offset: offset, width: Int(width), height: Int(height), into: &pixels, bytesPerRow: Int(bytesPerRow)) }
        let key: String
        if let currentKey {
            key = currentKey
        } else {
            switch SyncHub.shared.open(source, descriptor: desc, data: data, timeout: timeout) {
            case let .success((opened, _)):
                let displaced = lock.withLock { () -> String? in
                    defer { reg = opened }
                    return reg?.key
                }
                if let displaced { source.close(displaced) }
                key = opened.key
            case let .failure(reason):
                if Self.isPermanent(reason) { lock.withLock { failed = true } }
                return false
            }
        }
        let direct = source as? LottieFrameSource
        if cache, let direct {
            if bytesPerRow == width * 4, direct.readCachedFrame(key: key, frame: Int(index), width: width, height: height, into: &pixels) { return true }
            if bytesPerRow > width * 4 {
                var tight = [UInt8](repeating: 0, count: Int(width) * 4 * Int(height))
                if direct.readCachedFrame(key: key, frame: Int(index), width: width, height: height, into: &tight) {
                    return Self.copy(from: FrameSourcePixels(rowBytes: Int(width) * 4, bytes: Data(tight), isLast: false), offset: 0, width: Int(width), height: Int(height), into: &pixels, bytesPerRow: Int(bytesPerRow))
                }
            }
        }
        let isSequential = step > 0, effStep = isSequential ? step : 1
        let capacity = (cache && isSequential) ? max(1, min(4, (1024 * 1024) / max(Int(width) * 4 * Int(height), 1))) : 1
        let count = isSequential ? max(1, min(capacity, Int(endFrame() - 1 - index) / Int(effStep) + 1)) : 1
        switch SyncHub.shared.frames(source, key: key, first: Int(index), count: count, step: Int(effStep), width: width, height: height, cache: cache, deferStore: cache && direct != nil, timeout: timeout) {
        case let .success(fetched):
            if cache, let direct { direct.storeCachedBatch(key: key, first: Int(index), count: count, step: Int(effStep), width: width, height: height, pixels: fetched.bytes) }
            if count > 1 { lock.withLock { batch = Batch(first: index, count: Int32(count), step: effStep, width: width, height: height, pixels: fetched) } }
            return Self.copy(from: fetched, offset: 0, width: Int(width), height: Int(height), into: &pixels, bytesPerRow: Int(bytesPerRow))
        case let .failure(reason):
            if Self.isPermanent(reason) { lock.withLock { failed = true } }
            return false
        }
    }

    private static func isPermanent(_ reason: FrameSourceFailure) -> Bool { reason == .loadFailed || reason == .invalidReply || reason == .unsupportedVideo }

    private static func copy(from pixels: FrameSourcePixels, offset: Int, width: Int, height: Int, into dst: inout [UInt8], bytesPerRow: Int) -> Bool {
        let srcRow = pixels.rowBytes, frameBytes = srcRow * height, base = offset * frameBytes
        guard srcRow >= width * 4, base + frameBytes <= pixels.bytes.count else { return false }
        if srcRow == bytesPerRow {
            dst.replaceSubrange(0 ..< frameBytes, with: pixels.bytes[base ..< base + frameBytes])
            return true
        }
        let copyBytes = width * 4
        for row in 0 ..< height {
            let s = base + row * srcRow, d = row * bytesPerRow
            dst.replaceSubrange(d ..< d + copyBytes, with: pixels.bytes[s ..< s + copyBytes])
            if copyBytes < bytesPerRow { for i in (d + copyBytes) ..< (d + bytesPerRow) { dst[i] = 0 } }
        }
        return true
    }
}
