import Foundation
import LottieRenderCore
import LottieRenderHelper
@testable import LottieRenderXPC
import PlatformServices
import XCTest

final class LottieFrameSourceTests: XCTestCase {
    private final class FakeAnimation: LottieAnimationRendering {
        let lottieTiming: (start: Int32, end: Int32, fps: Int32), lottieSize: (width: Int32, height: Int32) = (512, 256)
        init(end: Int32 = 30) { lottieTiming = (0, end, 30) }
        func setColor(_ color: LottieColorValue) {}
        func draw(_ batch: LottieFrameBatch, onto surface: AnyObject) -> Bool { false }
        func renderedFrame(_ index: Int32, width: Int32, height: Int32, bytesPerRow: Int32) -> Data? {
            var bytes = [UInt8](repeating: 0, count: Int(height) * Int(bytesPerRow))
            for y in 0 ..< Int(height) {
                for x in 0 ..< Int(width) { bytes[y * Int(bytesPerRow) + x * 4 ..< y * Int(bytesPerRow) + x * 4 + 4] = [UInt8(truncatingIfNeeded: x), UInt8(truncatingIfNeeded: y), UInt8(truncatingIfNeeded: index), 255] }
            }
            return Data(bytes)
        }
    }

    private final class Sink: FrameSourceSink {
        private let cond = NSCondition()
        var opened: [(String, FrameSourceInfo)] = [], openFailed: [(String, FrameSourceFailure)] = [], frames: [(UInt64, FrameSourcePixels)] = [], framesFailed: [(UInt64, FrameSourceFailure)] = []
        func opened(_ key: String, info: FrameSourceInfo) { record { opened.append((key, info)) } }
        func openFailed(_ key: String, reason: FrameSourceFailure) { record { openFailed.append((key, reason)) } }
        func frames(_ request: UInt64, pixels: FrameSourcePixels) { record { frames.append((request, pixels)) } }
        func framesFailed(_ request: UInt64, reason: FrameSourceFailure) { record { framesFailed.append((request, reason)) } }
        private func record(_ body: () -> Void) {
            cond.withLock {
                body()
                cond.broadcast()
            }
        }
        func wait(_ timeout: TimeInterval = 5, until predicate: (Sink) -> Bool) -> Bool {
            let limit = Date(timeIntervalSinceNow: timeout)
            return cond.withLock {
                while !predicate(self) { if !cond.wait(until: limit) { return predicate(self) } }
                return true
            }
        }
    }

    private final class Rig {
        let helpers = HeadlessIsolatedHelpers(), name = IsolatedHelper.lottieRender.name, lock = NSLock(), client: LottieIsolatedClient, source: LottieFrameSource, sink = Sink()
        var cores: [LottieHelperCore] = [], openCount = 0, renderCount = 0
        var intercept: ((IsolatedHelperRequest, @escaping (HeadlessIsolatedHelpers.Answer) -> Void) -> Bool)?

        init(frames: Int32 = 30) {
            let service = Platform.headless(isolatedHelpers: helpers).isolatedService(.lottieRender)
            client = LottieIsolatedClient { service }
            source = LottieFrameSource(client: client, maxInFlight: 16)
            source.attach(sink)
            helpers.handle(name) { [weak self] request, answer in
                guard let self else { return answer(.failure(.internalError)) }
                if let intercept = self.lock.withLock({ self.intercept }), intercept(request, answer) { return }
                let core = self.lock.withLock { () -> LottieHelperCore in
                    if request.operation == LottieOperation.open.id { self.openCount += 1 }
                    if request.operation == LottieOperation.render.id { self.renderCount += 1 }
                    while self.cores.count < self.helpers.launchCount(of: self.name) {
                        self.cores.append(LottieHelperCore(load: { $0.hasPrefix("lottie") ? FakeAnimation(end: frames) : nil }, inflateGzip: { _, _ in nil }))
                    }
                    return self.cores[self.cores.count - 1]
                }
                switch core.answer(request) {
                case let .success(payload): answer(.reply(payload))
                case let .failure(code): answer(.failure(code))
                }
            }
        }

        func register(_ id: String, data: Data? = nil, mirror: Bool = false) -> FrameSourceRegistration? {
            let bytes = data ?? Data("lottie-\(id)".utf8)
            return source.register(FrameSourceDescriptor(contentId: id, mirror: mirror)) { done in
                done(FrameSourceLoaded(data: bytes))
                return nil
            }
        }
    }

    func testHundredIdenticalPicturesOpenOnceAndMultiSinkReceivesBoth() throws {
        let rig = Rig(), second = Sink(), loadLock = NSLock(), gate = DispatchSemaphore(value: 0)
        rig.source.attach(second)
        var loads = 0
        let regs = (0 ..< 100).compactMap { _ in
            rig.source.register(FrameSourceDescriptor(contentId: "emoji/100", tintable: true)) { done in
                loadLock.withLock { loads += 1 }
                gate.wait()
                done(FrameSourceLoaded(data: Data("lottie-100".utf8)))
                return nil
            }
        }
        let key = try XCTUnwrap(regs.first?.key)
        for _ in 0 ..< 100 { rig.source.open(key) }
        gate.signal()
        XCTAssertTrue(rig.sink.wait { $0.opened.count == 1 } && second.wait { $0.opened.count == 1 })
        XCTAssertEqual([regs.count, loadLock.withLock { loads }, rig.lock.withLock { rig.openCount }], [100, 1, 1])
        rig.source.frames(1, key: key, first: 0, count: 1, step: 1, width: 4, height: 2)
        rig.source.frames((UInt64(1) << 63) | 1, key: key, first: 2, count: 1, step: 1, width: 4, height: 2, cache: true)
        XCTAssertTrue(rig.sink.wait { $0.frames.count == 2 } && second.wait { $0.frames.count == 2 })
        rig.source.detach(second)
        rig.source.frames(2, key: key, first: 3, count: 1, step: 1, width: 4, height: 2)
        XCTAssertTrue(rig.sink.wait { $0.frames.count == 3 } && second.frames.count == 2)
        for _ in 0 ..< 100 { rig.source.close(key) }
        withExtendedLifetime(regs) {}
    }

    func testTwentyByteReplyCacheParkMirrorStrikesAndInstall() throws {
        let legacyRig = Rig(), legacyReg = try XCTUnwrap(legacyRig.register("legacy/20"))
        legacyRig.lock.withLock {
            legacyRig.intercept = { req, answer in
                guard req.operation == LottieOperation.open.id else { return false }
                let legacy = IsolatedWriter.write { w in
                    w.put(Int64(1))
                    for v in [Int32(0), Int32(30), Int32(30)] { w.put(v) }
                }
                XCTAssertEqual(legacy.count, 20)
                answer(.unchecked(legacy))
                return true
            }
        }
        legacyRig.source.open(legacyReg.key)
        XCTAssertTrue(legacyRig.sink.wait { $0.openFailed.first?.1 == .invalidReply })

        let cacheRig = Rig(frames: 2), reg = try XCTUnwrap(cacheRig.register("cache/mirror", mirror: true))
        XCTAssertNil(LottieFrameSourceSession(source: cacheRig.source, descriptor: FrameSourceDescriptor(contentId: "main"), data: Data("lottie-main".utf8)))
        cacheRig.source.open(reg.key)
        XCTAssertTrue(cacheRig.sink.wait { $0.opened.count == 1 })
        cacheRig.source.frames(1, key: reg.key, first: 0, count: 2, step: 1, width: 3, height: 1, cache: true)
        XCTAssertTrue(cacheRig.sink.wait { $0.frames.count == 1 })
        XCTAssertEqual(Array(cacheRig.sink.frames[0].1.bytes.prefix(12)), [2, 0, 0, 255, 1, 0, 0, 255, 0, 0, 0, 255])
        cacheRig.source.park(reg.key)
        let rendersBefore = cacheRig.lock.withLock { cacheRig.renderCount }
        cacheRig.source.frames(2, key: reg.key, first: 0, count: 2, step: 1, width: 3, height: 1, cache: true)
        XCTAssertTrue(cacheRig.sink.wait { $0.frames.count == 2 })
        XCTAssertEqual(cacheRig.lock.withLock { cacheRig.renderCount }, rendersBefore)
        XCTAssertEqual(cacheRig.sink.frames[1].1.bytes, cacheRig.sink.frames[0].1.bytes)

        let badRig = Rig(), badData = Data("lottie-culprit".utf8), badReg = try XCTUnwrap(badRig.register("bad/culprit", data: badData))
        badRig.lock.withLock {
            badRig.intercept = { req, ans in
                guard req.operation == LottieOperation.open.id else { return false }
                ans(.blamedCrash)
                return true
            }
        }
        badRig.source.open(badReg.key)
        XCTAssertTrue(badRig.sink.wait { $0.openFailed.count == 1 } && badRig.client.hasTerminalFailure(LottieIsolatedClient.policyKey(for: badData)))

        let fullRig = Rig(), fullData = Data("lottie-full".utf8), fullKey = LottieIsolatedClient.policyKey(for: fullData), fullReg = try XCTUnwrap(fullRig.register("busy/full", data: fullData))
        fullRig.lock.withLock {
            fullRig.intercept = { req, ans in
                guard req.operation == LottieOperation.open.id else { return false }
                ans(.failure(.resourceLimit))
                return true
            }
        }
        fullRig.source.open(fullReg.key)
        XCTAssertTrue(fullRig.sink.wait { $0.openFailed.first?.1 == .loadFailed } && fullRig.client.failureCount(fullKey) == 0 && fullRig.client.suspicionCount(fullKey) == 0)

        let previous = FrameSource.shared
        defer { FrameSource.install(previous) }
        FrameSource.install(nil)
        let pool = LottieRenderPool.install()
        XCTAssertTrue(FrameSource.shared === pool.frameSource)
        withExtendedLifetime((legacyReg, reg, badReg, fullReg)) {}
    }

    func testCleanLoopClearsStrikesTemporaryPoisonRecoversAndSetColorWakesRender() throws {
        var now: TimeInterval = 100
        let rig = Rig(frames: 2), data = Data("lottie-a3".utf8), policyKey = LottieIsolatedClient.policyKey(for: data)
        rig.client.clock = { now }
        let session = try XCTUnwrap(LottieFrameSourceSession(source: rig.source, descriptor: FrameSourceDescriptor(contentId: "a3/clean"), data: data, allowMainThread: true))
        rig.client.recordFailure(policyKey, "slow")
        XCTAssertEqual(rig.client.failureCount(policyKey), 1)
        now += 1
        var pixels = [UInt8](repeating: 0, count: 16)
        for frame: Int32 in [0, 1, 0] { XCTAssertTrue(session.render(frame: frame, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8)) }
        XCTAssertEqual(rig.client.failureCount(policyKey), 0)
        for _ in 0 ..< LottieIsolatedClient.failuresBeforePoisoned { rig.client.recordFailure(policyKey, "slow") }
        XCTAssertTrue(rig.client.isPoisoned(policyKey) && !rig.client.hasTerminalFailure(policyKey))
        XCTAssertFalse(session.render(frame: 1, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8) || session.hasTerminalFailure)
        now += 20
        XCTAssertTrue(session.render(frame: 0, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8))

        let started = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        final class State { var ok = true, answer: ((HeadlessIsolatedHelpers.Answer) -> Void)? }
        let state = State()
        rig.lock.withLock {
            rig.intercept = { req, ans in
                guard req.operation == LottieOperation.render.id else { return false }
                rig.lock.withLock { state.answer = ans }
                started.signal()
                return true
            }
        }
        let t0 = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global().async {
            var buf = [UInt8](repeating: 0, count: 16)
            state.ok = session.render(frame: 1, pixels: &buf, width: 2, height: 2, bytesPerRow: 8, timeout: 5)
            finished.signal()
        }
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
        session.setColor(keyPath: "a.**", red: 1, green: 0, blue: 0)
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(!state.ok && ProcessInfo.processInfo.systemUptime - t0 < 2.0)
        rig.lock.withLock { state.answer?(.failure(.internalError)) }
    }

    func testIdleHelperLossReopensOnceWhileLiveInvalidRequestDoesNotRetry() throws {
        let rig = Rig(), regA = try XCTUnwrap(rig.register("idle/a"))
        rig.source.open(regA.key)
        XCTAssertTrue(rig.sink.wait { $0.opened.count == 1 })
        rig.helpers.crash(rig.name)
        let deadline = Date(timeIntervalSinceNow: 2)
        while rig.helpers.isRunning(rig.name) && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        Thread.sleep(forTimeInterval: 0.02)
        let opensBefore = rig.lock.withLock { rig.openCount }
        rig.source.frames(2, key: regA.key, first: 0, count: 1, step: 1, width: 4, height: 2)
        XCTAssertTrue(rig.sink.wait { $0.frames.contains { $0.0 == 2 } || $0.framesFailed.contains { $0.0 == 2 } })
        XCTAssertTrue(rig.sink.frames.contains { $0.0 == 2 })
        XCTAssertEqual(rig.lock.withLock { rig.openCount }, opensBefore + 1)
        rig.source.frames(3, key: regA.key, first: 99, count: 1, step: 1, width: 4, height: 2)
        XCTAssertTrue(rig.sink.wait { $0.framesFailed.contains { $0.0 == 3 && $0.1 == .invalidRequest } })
        XCTAssertEqual(rig.lock.withLock { rig.openCount }, opensBefore + 1)
        withExtendedLifetime(regA) {}
    }
}
