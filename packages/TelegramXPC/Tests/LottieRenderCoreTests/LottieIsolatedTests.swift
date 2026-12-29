import Foundation
import LottieRenderCore
import LottieRenderHelper
@testable import LottieRenderXPC
import PlatformServices
import XCTest

final class LottieIsolatedTests: XCTestCase {
    private final class Animation: LottieAnimationRendering {
        var failing: Int32?
        var colors: [String] = []
        let lottieTiming: (start: Int32, end: Int32, fps: Int32)
        let lottieSize: (width: Int32, height: Int32) = (512, 256)

        init(end: Int32 = 30) { lottieTiming = (0, end, 30) }
        func setColor(_ color: LottieColorValue) { colors.append(color.keyPath) }

        func renderedFrame(_ index: Int32, width: Int32, height: Int32, bytesPerRow: Int32) -> Data? {
            index == failing ? nil : Data(repeating: UInt8(index), count: Int(height) * Int(bytesPerRow))
        }
    }

    private let helperName = IsolatedHelper.lottieRender.name
    private let lock = NSLock()
    private var helpers = HeadlessIsolatedHelpers()
    private var cores: [LottieHelperCore] = []
    private var animations: [Animation] = []
    private var renderCost: TimeInterval = 0.01
    private var ticks: TimeInterval = 0
    private var animationEnd: Int32 = 30
    private var openCount = 0
    private var renderCount = 0
    private var override: ((IsolatedHelperRequest) -> HeadlessIsolatedHelpers.Answer)?
    private var intercept: ((IsolatedHelperRequest, @escaping (HeadlessIsolatedHelpers.Answer) -> Void) -> Bool)?

    private func core() -> LottieHelperCore {
        lock.withLock {
            while cores.count < helpers.launchCount(of: helperName) {
                let end = animationEnd
                cores.append(LottieHelperCore(load: { [unowned self] in
                    guard $0.hasPrefix("animation") else { return nil }
                    let animation = Animation(end: end)
                    lock.withLock { animations.append(animation) }
                    return animation
                }, inflateGzip: { _, _ in nil }, clock: { [unowned self] in
                    lock.withLock {
                        defer { ticks += renderCost }
                        return ticks
                    }
                }))
            }
            return cores[cores.count - 1]
        }
    }

    private func serve(_ request: IsolatedHelperRequest, _ answer: @escaping (HeadlessIsolatedHelpers.Answer) -> Void) {
        if let intercept = lock.withLock({ intercept }), intercept(request, answer) { return }
        if let override = lock.withLock({ override }) { return answer(override(request)) }
        lock.withLock {
            if request.operation == LottieOperation.open.id { openCount += 1 }
            if request.operation == LottieOperation.render.id { renderCount += 1 }
        }
        switch core().answer(request) {
        case let .success(payload): answer(.reply(payload))
        case let .failure(code): answer(.failure(code))
        }
    }

    private var service: IsolatedService { Platform.headless(isolatedHelpers: helpers).isolatedService(.lottieRender) }

    private func makeClient() -> (LottieIsolatedClient, IsolatedService) {
        helpers.handle(helperName) { [unowned self] in serve($0, $1) }
        let service = self.service
        return (LottieIsolatedClient { service }, service)
    }

    private func wait<T>(_ body: (@escaping (Result<T, IsolatedServiceError>) -> Void) -> Void) -> Result<T, IsolatedServiceError> {
        let done = DispatchSemaphore(value: 0)
        var outcome: Result<T, IsolatedServiceError> = .failure(.unavailable)
        body { outcome = $0; done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
        return outcome
    }

    private func error<T>(_ result: Result<T, IsolatedServiceError>) -> IsolatedServiceError? {
        if case let .failure(error) = result { return error }
        return nil
    }

    private func open(_ client: LottieIsolatedClient, _ text: String = "animation") throws -> LottieIsolatedAnimation {
        try wait { client.open(Data(text.utf8), completion: $0) }.get()
    }

    private func batch(_ frame: Int32 = 2, _ count: Int32 = 1, _ step: Int32 = 1) -> LottieFrameBatch {
        LottieFrameBatch(frame: frame, count: count, step: step, width: 3, height: 2, bytesPerRow: 16)!
    }

    private func render(_ client: LottieIsolatedClient, _ animation: LottieIsolatedAnimation, frame: Int32 = 2, count: Int32 = 1, step: Int32 = 1,
                        colors: [LottieColorValue] = []) -> Result<([Data], TimeInterval), IsolatedServiceError> {
        let req = batch(frame, count, step)
        return wait { client.renderBytes(animation, req, colors: colors, completion: $0) }.map { (LottieRenderReply.frames($0.0, batch: req), $0.1) }
    }

    private func raw(_ payload: LottiePayload, on service: IsolatedService) -> Result<Data, IsolatedServiceError> {
        wait { service.submit(payload.operation.id, payload: payload.encode()!, timeout: 5, completion: $0) }
    }

    func testBatchesRoundTripWithTheirRenderTime() throws {
        let (client, _) = makeClient()
        let animation = try open(client)
        XCTAssertEqual([animation.start, animation.end, animation.fps, animation.width, animation.height], [0, 30, 30, 512, 256])
        let batch = try render(client, animation, frame: 2, count: 3, step: 2).get()
        XCTAssertEqual(batch.0, [2, 4, 6].map { Data(repeating: $0, count: 32) })
        XCTAssertEqual(batch.1, 0.01, accuracy: 1e-6)
        let colors = ["a.**", "b"].compactMap { LottieColorValue(keyPath: $0, red: 2, green: 0, blue: 0) }
        for used in [Array(colors.prefix(1)), Array(colors.prefix(1)), colors] { XCTAssertNoThrow(try render(client, animation, colors: used).get()) }
        XCTAssertEqual(animations.first?.colors, ["a.**", "a.**", "b"])
        XCTAssertNoThrow(try wait { client.close(animation, completion: $0) }.get())
        XCTAssertEqual(cores.first?.instanceCount, 0)
    }

    func testMalformedInputAndOversizedBatchesAreRefused() throws {
        let (client, service) = makeClient()
        for input in [Data("{".utf8), Data([0xff, 0xfe, 0x00])] {
            XCTAssertEqual(error(wait { client.open(input, completion: $0) }), .rejected(.malformedInput))
        }
        XCTAssertEqual(error(wait { client.open(Data(), completion: $0) }), .invalidRequest)
        XCTAssertEqual(error(wait { client.open(Data([1]), options: LottieRenderOptions(fitzModifier: 9), completion: $0) }), .invalidRequest)
        XCTAssertEqual(error(raw(.open(input: Data("animation".utf8), options: Data("{".utf8)), on: service)), .rejected(.malformedInput))
        let animation = try open(client)
        let sent = helpers.receivedPayloads(of: helperName).count
        for (frame, count, step): (Int32, Int32, Int32) in [(29, 2, 2), (31, 1, 1)] {
            XCTAssertEqual(error(render(client, animation, frame: frame, count: count, step: step)), .invalidRequest)
        }
        XCTAssertEqual(helpers.receivedPayloads(of: helperName).count, sent)
        var oversized = LottiePayload.render(id: animation.id, batch: batch(), colors: []).encode()!
        oversized[15] = 5
        XCTAssertEqual(error(wait { service.submit(LottieOperation.render.id, payload: oversized, timeout: 5, completion: $0) }), .invalidRequest)
        XCTAssertEqual(error(wait { service.submit(LottieOperation.open.id, payload: Data(count: LottieRenderLimits.maximumJSONSize + 1033), timeout: 5, completion: $0) }),
                       .invalidRequest)
        XCTAssertEqual(helpers.receivedPayloads(of: helperName).count, sent)
        XCTAssertNoThrow(try render(client, animation).get())
        XCTAssertEqual(helpers.launchCount(of: helperName), 1)
    }

    func testStaleHandlesAfterCloseAndReconnectAreRejected() throws {
        let (client, service) = makeClient()
        let closed = try open(client)
        XCTAssertNoThrow(try wait { client.close(closed, completion: $0) }.get())
        XCTAssertFalse(client.isLive(closed))
        XCTAssertEqual(error(render(client, closed)), .invalidRequest)
        XCTAssertEqual(error(wait { client.close(closed, completion: $0) }), .invalidRequest)
        XCTAssertEqual(error(raw(.render(id: closed.id, batch: batch(), colors: []), on: service)),
                       .rejected(.malformedInput))
        XCTAssertEqual(error(raw(.close(id: closed.id), on: service)), .rejected(.malformedInput))

        let first = try open(client)
        override = { _ in .crash }
        XCTAssertEqual(error(render(client, first)), .connectionLost)
        XCTAssertFalse(client.isLive(first))
        override = nil
        XCTAssertEqual(error(render(client, first)), .invalidRequest)
        XCTAssertEqual(error(raw(.render(id: first.id, batch: batch(), colors: []), on: service)),
                       .rejected(.malformedInput))
        let second = try open(client)
        XCTAssertNoThrow(try render(client, second).get())
        XCTAssertEqual(helpers.launchCount(of: helperName), 2)
        XCTAssertEqual(cores.map(\.instanceCount), [1, 1])
    }

    func testAFailedBatchPublishesNoFrames() throws {
        let (client, _) = makeClient()
        let animation = try open(client)
        animations[0].failing = 3
        XCTAssertEqual(error(render(client, animation, frame: 2, count: 2)), .rejected(.internalError))
        XCTAssertTrue(client.isLive(animation))
        XCTAssertNoThrow(try render(client, animation, frame: 4, count: 2).get())

        override = { _ in .reply(Data(count: 32 + 8)) }
        XCTAssertEqual(error(render(client, animation, count: 2)), .rejected(.internalError))
        override = nil

        for body in [Data(count: 32), Data(count: 32) + Data([0xff, 0, 0, 0, 0, 0, 0, 0]), Data(count: 41)] {
            helpers = HeadlessIsolatedHelpers()
            cores = []
            let (compromised, _) = makeClient()
            let other = try open(compromised)
            override = { _ in .unchecked(body) }
            XCTAssertEqual(error(render(compromised, other)), .invalidReply)
            XCTAssertFalse(compromised.isLive(other))
            XCTAssertTrue(compromised.hasTerminalFailure(other.key))
            override = nil
            XCTAssertEqual(error(wait { compromised.open(Data("animation".utf8), completion: $0) }), .invalidRequest)
        }
    }

    func testACrashDisablesOnlyTheAnimationThatCausedIt() throws {
        let (client, _) = makeClient()
        let culprit = try open(client)
        override = { _ in .blamedCrash }
        XCTAssertEqual(error(render(client, culprit)), .crashed)
        XCTAssertTrue(client.hasTerminalFailure(culprit.key))
        XCTAssertFalse(client.isLive(culprit))
        override = nil
        XCTAssertEqual(error(wait { client.open(Data("animation".utf8), completion: $0) }), .invalidRequest)
        XCTAssertNoThrow(try wait { client.warmUp(completion: $0) }.get())
        XCTAssertEqual(helpers.launchCount(of: helperName), 2)
    }

    func testBlamedCrashOnOpenAndCloseDisablesAnimation() throws {
        let (client, _) = makeClient()
        let openData = Data("animation-blame-open".utf8)
        let openKey = LottieIsolatedClient.policyKey(for: openData)
        override = { _ in .blamedCrash }
        XCTAssertEqual(error(wait { client.open(openData, completion: $0) }), .crashed)
        XCTAssertTrue(client.hasTerminalFailure(openKey))
        override = nil
        XCTAssertEqual(error(wait { client.open(openData, completion: $0) }), .invalidRequest)

        let closeData = Data("animation-blame-close".utf8)
        let opened = try open(client, "animation-blame-close")
        override = { _ in .blamedCrash }
        XCTAssertEqual(error(wait { client.close(opened, completion: $0) }), .crashed)
        XCTAssertTrue(client.hasTerminalFailure(opened.key))
        override = nil
        XCTAssertEqual(error(wait { client.open(closeData, completion: $0) }), .invalidRequest)
    }

    func testOneLossIsASuspicionPerAnimation() throws {
        let (client, _) = makeClient()
        for round in 1 ... 2 {
            let animation = try open(client)
            override = { _ in .crash }
            XCTAssertEqual(error(render(client, animation)), .connectionLost)
            override = nil
            XCTAssertEqual(client.failureCount(animation.key), round == 1 ? 0 : 1)
            XCTAssertFalse(client.isPoisoned(animation.key))
        }
    }

    func testOpenFinishingAfterDisableClosesHandle() throws {
        final class Box<T>: @unchecked Sendable {
            private let lock = NSLock()
            private var value: T?
            func set(_ v: T) { lock.withLock { value = v } }
            func get() -> T? { lock.withLock { value } }
        }

        let (client, _) = makeClient()
        let data = Data("animation-late-open".utf8)
        let culprit = try open(client, "animation-late-open")
        let slots = IsolatedHelper.lottieRender.maximumConcurrentRequests
        let allHeld = DispatchSemaphore(value: 0)
        var heldAnswers: [(IsolatedHelperRequest, (HeadlessIsolatedHelpers.Answer) -> Void)] = []
        lock.withLock {
            intercept = { [unowned self] req, ans in
                guard helpers.launchCount(of: helperName) == 1 else { return false }
                let count = lock.withLock { () -> Int in
                    heldAnswers.append((req, ans))
                    return heldAnswers.count
                }
                if count == slots { allHeld.signal() }
                return true
            }
        }
        defer { lock.withLock { intercept = nil } }

        let renderDone = DispatchSemaphore(value: 0)
        client.renderBytes(culprit, batch()) { _ in renderDone.signal() }
        for _ in 1 ..< slots { client.warmUp() }
        XCTAssertEqual(allHeld.wait(timeout: .now() + 2), .success)

        let lateResult = Box<Result<LottieIsolatedAnimation, IsolatedServiceError>>()
        let openDone = DispatchSemaphore(value: 0)
        client.open(data) { result in
            lateResult.set(result)
            openDone.signal()
        }
        Thread.sleep(forTimeInterval: 0.02)

        lock.withLock { intercept = nil }
        let culpritAnswer = lock.withLock { heldAnswers.first(where: { $0.0.operation == LottieOperation.render.id })?.1 }
        culpritAnswer?(.blamedCrash)

        XCTAssertEqual(renderDone.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(openDone.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(client.hasTerminalFailure(culprit.key))
        XCTAssertEqual(error(try XCTUnwrap(lateResult.get())), .invalidRequest)
        XCTAssertEqual(helpers.launchCount(of: helperName), 2)
        let deadline = Date(timeIntervalSinceNow: 2)
        while (cores.last?.instanceCount ?? 0) > 0 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertEqual(cores.last?.instanceCount, 0)
    }

    func testLargeFramesWaitInTheClientAndEveryWayOutMakesRoom() throws {
        let sent = NSCondition(), large = try XCTUnwrap(LottieFrameBatch(frame: 2, count: 1, step: 1, width: 2048, height: 2560, bytesPerRow: 8192))
        var answers: [(HeadlessIsolatedHelpers.Answer) -> Void] = [], count = 0, isHeld = true
        helpers.handle(helperName) { [unowned self] request, answer in
            guard request.operation == LottieOperation.render.id, sent.withLock({ isHeld }) else { return serve(request, answer) }
            sent.withLock { answers.append(answer); count += 1; sent.broadcast() }
        }
        func reply(_ answer: HeadlessIsolatedHelpers.Answer) { sent.withLock { answers.removeFirst() }(answer) }
        let service = self.service, client = LottieIsolatedClient { service }, animations = try (0 ..< 9).map { _ in try open(client) }
        func awaitSent(_ expected: Int, inFlight: Int = 3) {
            sent.withLock { while count < expected, sent.wait(until: Date(timeIntervalSinceNow: 10)) {} }
            XCTAssertEqual(sent.withLock { [count, answers.count] }, [expected, inFlight])
        }
        let results = animations.map { _ in expectation(description: "answered") }
        var errors = [IsolatedServiceError?](repeating: nil, count: animations.count)
        for (index, animation) in animations.enumerated() {
            client.renderBytes(animation, large) { [self] result in
                sent.withLock { errors[index] = error(result) }
                results[index].fulfill()
            }
        }
        awaitSent(3)
        reply(.reply(LottieRenderReply.encode(Data(count: large.byteCount), duration: 0)))
        awaitSent(4)
        reply(.failure(.internalError))
        awaitSent(5)
        client.close(animations[5])
        reply(.failure(.cancelled))
        awaitSent(6)
        reply(.crash)
        wait(for: results, timeout: 10)
        XCTAssertEqual(errors, [nil, .rejected(.internalError), .rejected(.cancelled), .connectionLost, .connectionLost, .invalidRequest, .connectionLost, .invalidRequest, .invalidRequest])
        sent.withLock { answers.removeAll() }
        awaitSent(6, inFlight: 0)
        sent.withLock { isHeld = false }
        let next = try open(client)
        let tooLarge = try XCTUnwrap(LottieFrameBatch(frame: 2, count: 1, step: 1, width: 4096, height: 4097, bytesPerRow: 16384))
        XCTAssertEqual(error(wait { client.renderBytes(next, tooLarge, completion: $0) }), .invalidRequest)
        XCTAssertEqual(try wait { client.renderBytes(next, large, completion: $0) }.get().0, Data(repeating: 2, count: large.byteCount))
    }

    func testOpenAnimationsKeepTheirHelper() throws {
        helpers.handle(helperName) { [unowned self] in serve($0, $1) }
        let helper = IsolatedHelper.lottieRender
        var limits = helper.limits
        limits.idleTime = 0.05
        let service = IsolatedTransport(helper: helper, backend: helpers, limits: limits), client = LottieIsolatedClient { service }
        let animation = try open(client)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertNoThrow(try render(client, animation).get())
        XCTAssertEqual(helpers.launchCount(of: helperName), 1)
        XCTAssertNoThrow(try wait { client.close(animation, completion: $0) }.get())
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertNoThrow(try wait { client.warmUp(completion: $0) }.get())
        XCTAssertEqual(helpers.launchCount(of: helperName), 2)
    }

    private final class Sink: FrameSourceSink {
        enum Event: Equatable {
            case opened(String)
            case openFailed(String, FrameSourceFailure)
            case frames(UInt64, Data)
            case framesFailed(UInt64, FrameSourceFailure)
        }

        private let cond = NSCondition()
        var events: [Event] = []

        func opened(_ key: String, info: FrameSourceInfo) { push(.opened(key)) }
        func openFailed(_ key: String, reason: FrameSourceFailure) { push(.openFailed(key, reason)) }
        func frames(_ request: UInt64, pixels: FrameSourcePixels) { push(.frames(request, pixels.bytes)) }
        func framesFailed(_ request: UInt64, reason: FrameSourceFailure) { push(.framesFailed(request, reason)) }

        private func push(_ event: Event) {
            cond.withLock {
                events.append(event)
                cond.broadcast()
            }
        }

        func wait(_ expected: Event, timeout: TimeInterval = 5) -> Bool {
            let limit = Date(timeIntervalSinceNow: timeout)
            return cond.withLock {
                while !events.contains(expected) { if !cond.wait(until: limit) { return events.contains(expected) } }
                return true
            }
        }
    }

    private func makeSource(end: Int32 = 30) -> (LottieIsolatedClient, LottieFrameSource, Sink) {
        animationEnd = end
        let (client, _) = makeClient()
        let source = LottieFrameSource(client: client, maxInFlight: 16)
        let sink = Sink()
        source.attach(sink)
        return (client, source, sink)
    }

    private func register(_ source: LottieFrameSource, _ id: String) -> FrameSourceRegistration? {
        let bytes = Data("animation-\(id)".utf8)
        return source.register(FrameSourceDescriptor(contentId: id)) { done in
            done(FrameSourceLoaded(data: bytes))
            return nil
        }
    }

    func testFrameSourceBorderOpenMultiSinkCacheParkTwentyByteReplyAndInstall() throws {
        let (_, source, sink) = makeSource(end: 2)
        let legacyReg = try XCTUnwrap(register(source, "legacy/20"))
        lock.withLock {
            override = { _ in
                let legacy = IsolatedWriter.write { w in
                    w.put(Int64(1))
                    for v in [Int32(0), Int32(30), Int32(30)] { w.put(v) }
                }
                XCTAssertEqual(legacy.count, 20)
                return .unchecked(legacy)
            }
        }
        source.open(legacyReg.key)
        XCTAssertTrue(sink.wait(.openFailed(legacyReg.key, .invalidReply)))
        lock.withLock { override = nil }

        let second = Sink()
        source.attach(second)
        let reg = try XCTUnwrap(register(source, "border/cache"))
        XCTAssertNil(LottieFrameSourceSession(source: source, descriptor: FrameSourceDescriptor(contentId: "main"), data: Data("animation-main".utf8)))
        source.open(reg.key)
        source.open(reg.key)
        XCTAssertTrue(sink.wait(.opened(reg.key)) && second.wait(.opened(reg.key)))
        XCTAssertEqual(lock.withLock { openCount }, 1)
        let expected = Data(repeating: 0, count: 12) + Data(repeating: 1, count: 12)
        source.frames(1, key: reg.key, first: 0, count: 2, step: 1, width: 3, height: 1, cache: true)
        XCTAssertTrue(sink.wait(.frames(1, expected)) && second.wait(.frames(1, expected)))
        source.detach(second)
        source.park(reg.key)
        let rendersBefore = lock.withLock { renderCount }
        source.frames(2, key: reg.key, first: 0, count: 2, step: 1, width: 3, height: 1, cache: true)
        XCTAssertTrue(sink.wait(.frames(2, expected)))
        XCTAssertEqual(lock.withLock { renderCount }, rendersBefore)
        XCTAssertEqual(second.events.count, 2)

        let previous = FrameSource.shared
        defer { FrameSource.install(previous) }
        FrameSource.install(nil)
        let pool = LottieRenderPool.install()
        XCTAssertTrue(FrameSource.shared === pool.frameSource)
        withExtendedLifetime((legacyReg, reg)) {}
    }

    func testFrameSourceCleanLoopTemporaryPoisonAndSetColorWake() throws {
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Bool
            init(_ value: Bool) { self.value = value }
            func set(_ next: Bool) { lock.withLock { value = next } }
            func get() -> Bool { lock.withLock { value } }
        }

        var now: TimeInterval = 100
        let (client, source, _) = makeSource(end: 2)
        let data = Data("animation-a3".utf8)
        let policyKey = LottieIsolatedClient.policyKey(for: data)
        client.clock = { now }
        let session = try XCTUnwrap(LottieFrameSourceSession(
            source: source,
            descriptor: FrameSourceDescriptor(contentId: "a3/clean"),
            data: data,
            allowMainThread: true
        ))
        client.recordFailure(policyKey, "slow")
        XCTAssertEqual(client.failureCount(policyKey), 1)
        now += 1
        var pixels = [UInt8](repeating: 0, count: 16)
        for frame: Int32 in [0, 1, 0] {
            XCTAssertTrue(session.render(frame: frame, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8))
        }
        XCTAssertEqual(client.failureCount(policyKey), 0)
        for _ in 0 ..< LottieIsolatedClient.failuresBeforePoisoned { client.recordFailure(policyKey, "slow") }
        var bigger = [UInt8](repeating: 0, count: 32)
        XCTAssertFalse(session.render(frame: 1, pixels: &bigger, width: 4, height: 2, bytesPerRow: 16) || session.hasTerminalFailure)
        now += 20
        XCTAssertTrue(session.render(frame: 0, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8))

        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        var pendingAnswer: ((HeadlessIsolatedHelpers.Answer) -> Void)?
        let ok = Flag(true)
        lock.withLock {
            intercept = { [unowned self] req, ans in
                guard req.operation == LottieOperation.render.id else { return false }
                lock.withLock { pendingAnswer = ans }
                started.signal()
                return true
            }
        }
        defer { lock.withLock { intercept = nil } }
        let t0 = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global().async {
            var buf = [UInt8](repeating: 0, count: 32)
            ok.set(session.render(frame: 1, pixels: &buf, width: 4, height: 2, bytesPerRow: 16, timeout: 5))
            finished.signal()
        }
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
        session.setColor(keyPath: "a.**", red: 1, green: 0, blue: 0)
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(!ok.get() && ProcessInfo.processInfo.systemUptime - t0 < 2.0)
        lock.withLock { pendingAnswer?(.failure(.internalError)) }
    }

    func testFrameSourceIdleHelperLossReopensOnceWhileLiveInvalidRequestDoesNotRetry() throws {
        let (_, source, sink) = makeSource()
        let regA = try XCTUnwrap(register(source, "idle/a"))
        source.open(regA.key)
        XCTAssertTrue(sink.wait(.opened(regA.key)))
        helpers.crash(helperName)
        let deadline = Date(timeIntervalSinceNow: 2)
        while helpers.isRunning(helperName) && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        Thread.sleep(forTimeInterval: 0.02)
        let opensBefore = lock.withLock { openCount }
        source.frames(2, key: regA.key, first: 0, count: 1, step: 1, width: 4, height: 2)
        XCTAssertTrue(sink.wait(.frames(2, Data(repeating: 0, count: 32))))
        XCTAssertEqual(lock.withLock { openCount }, opensBefore + 1)
        source.frames(3, key: regA.key, first: 99, count: 1, step: 1, width: 4, height: 2)
        XCTAssertTrue(sink.wait(.framesFailed(3, .invalidRequest)))
        XCTAssertEqual(lock.withLock { openCount }, opensBefore + 1)
        withExtendedLifetime(regA) {}
    }

    func testSource5ProtocolViolationAndRenderRefusalReopenWithoutPermanentDeath() throws {
        let (client, source, _) = makeSource(end: 30)
        let dataA = Data("animation-pvA".utf8)
        let dataB = Data("animation-pvB".utf8)
        let keyA = LottieIsolatedClient.policyKey(for: dataA)
        let keyB = LottieIsolatedClient.policyKey(for: dataB)
        let sA = try XCTUnwrap(LottieFrameSourceSession(
            source: source,
            descriptor: FrameSourceDescriptor(contentId: "s5/pvA"),
            data: dataA,
            allowMainThread: true
        ))
        let sB = try XCTUnwrap(LottieFrameSourceSession(
            source: source,
            descriptor: FrameSourceDescriptor(contentId: "s5/pvB"),
            data: dataB,
            allowMainThread: true
        ))
        var pixels = [UInt8](repeating: 0, count: 16)
        let opensBeforePV = lock.withLock { openCount }
        lock.withLock {
            var tripped = false
            intercept = { [unowned self] req, ans in
                guard req.operation == LottieOperation.render.id else { return false }
                let fire = lock.withLock { () -> Bool in
                    if tripped { return false }
                    tripped = true
                    return true
                }
                if fire {
                    ans(.bytes(Data([0xff, 0xff, 0xff, 0xff])))
                    return true
                }
                return false
            }
        }
        defer { lock.withLock { intercept = nil } }
        XCTAssertTrue(sA.render(frame: 0, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8))
        XCTAssertFalse(sA.hasTerminalFailure)
        XCTAssertEqual(client.failureCount(keyA), 0)
        XCTAssertEqual(client.failureCount(keyB), 0)
        XCTAssertGreaterThan(lock.withLock { openCount }, opensBeforePV)
        XCTAssertTrue(sB.render(frame: 0, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8))
        XCTAssertFalse(sB.hasTerminalFailure)

        for code: IsolatedFailureCode in [.internalError, .malformedInput] {
            let opensBefore = lock.withLock { openCount }
            lock.withLock {
                var failedOnce = false
                intercept = { [unowned self] req, ans in
                    guard req.operation == LottieOperation.render.id else { return false }
                    let fire = lock.withLock { () -> Bool in
                        if failedOnce { return false }
                        failedOnce = true
                        return true
                    }
                    if fire {
                        ans(.failure(code))
                        return true
                    }
                    return false
                }
            }
            let frame: Int32 = code == .internalError ? 1 : 10
            XCTAssertTrue(sA.render(frame: frame, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8))
            XCTAssertFalse(sA.hasTerminalFailure)
            XCTAssertEqual(lock.withLock { openCount }, opensBefore + 1)
        }

        let freshData = Data("animation-fresh-refuse".utf8)
        let freshKey = LottieIsolatedClient.policyKey(for: freshData)
        let fresh = try XCTUnwrap(LottieFrameSourceSession(
            source: source,
            descriptor: FrameSourceDescriptor(contentId: "s5/fresh"),
            data: freshData,
            allowMainThread: true
        ))
        lock.withLock {
            var failedOnce = false
            intercept = { [unowned self] req, ans in
                guard req.operation == LottieOperation.render.id else { return false }
                let fire = lock.withLock { () -> Bool in
                    if failedOnce { return false }
                    failedOnce = true
                    return true
                }
                if fire {
                    ans(.failure(.internalError))
                    return true
                }
                return false
            }
        }
        XCTAssertTrue(fresh.render(frame: 0, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8))
        XCTAssertEqual(client.failureCount(freshKey), 1)
    }

    func testSource5UncachedSessionBatchesUpToFourFramesAndAttachNilAndSetColorDuringReopen() throws {
        let (_, source, _) = makeSource(end: 30)
        let session = try XCTUnwrap(LottieFrameSourceSession(
            source: source,
            descriptor: FrameSourceDescriptor(contentId: "s5/batch"),
            data: Data("animation-batch".utf8),
            cache: false,
            allowMainThread: true
        ))
        var pixels = [UInt8](repeating: 0, count: 16)
        let beforeRenders = lock.withLock { renderCount }
        for frame: Int32 in 0 ..< 5 {
            XCTAssertTrue(session.render(frame: frame, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8))
            XCTAssertEqual(pixels[0], UInt8(frame))
        }
        XCTAssertEqual(lock.withLock { renderCount } - beforeRenders, 2)

        source.attach(nil)
        XCTAssertTrue(session.render(frame: 6, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8, timeout: 0.5))
        XCTAssertEqual(pixels[0], 6)

        session.setColor(keyPath: "a.**", red: 1, green: 0, blue: 0)
        let openStarted = DispatchSemaphore(value: 0)
        let openRelease = DispatchSemaphore(value: 0)
        let renderDone = DispatchSemaphore(value: 0)
        lock.withLock {
            var heldOnce = false
            intercept = { [unowned self] req, ans in
                guard req.operation == LottieOperation.open.id else { return false }
                let hold = lock.withLock { () -> Bool in
                    if heldOnce { return false }
                    heldOnce = true
                    return true
                }
                guard hold else { return false }
                DispatchQueue.global().async {
                    openStarted.signal()
                    _ = openRelease.wait(timeout: .now() + 2)
                    self.serve(req, ans)
                }
                return true
            }
        }
        defer { lock.withLock { intercept = nil } }
        DispatchQueue.global().async {
            var buf = [UInt8](repeating: 0, count: 16)
            _ = session.render(frame: 7, pixels: &buf, width: 2, height: 2, bytesPerRow: 8, timeout: 2)
            renderDone.signal()
        }
        XCTAssertEqual(openStarted.wait(timeout: .now() + 2), .success)
        session.setColor(keyPath: "b.**", red: 0, green: 1, blue: 0)
        openRelease.signal()
        XCTAssertEqual(renderDone.wait(timeout: .now() + 2), .success)
        lock.withLock { intercept = nil }
        XCTAssertTrue(session.render(frame: 8, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8, timeout: 2))
        XCTAssertEqual(lock.withLock { animations.last?.colors }, ["a.**", "b.**"])
    }

    func testSource5RenderWaitingRetriesDeadlineLateFrameMainThreadAndCloseDuringLoad() throws {
        let (_, source, _) = makeSource(end: 30)
        let smallLimit = LottieFrameSourceSession(
            source: source,
            descriptor: FrameSourceDescriptor(contentId: "s5/limit"),
            data: Data("animation-oversized".utf8),
            maximumOutputSize: 4,
            allowMainThread: true
        )
        XCTAssertNil(smallLimit)

        let session = try XCTUnwrap(LottieFrameSourceSession(
            source: source,
            descriptor: FrameSourceDescriptor(contentId: "s5/wait"),
            data: Data("animation-wait".utf8),
            maximumOutputSize: 1024,
            allowMainThread: true
        ))
        var failuresLeft = 2
        lock.withLock {
            intercept = { [unowned self] req, ans in
                guard req.operation == LottieOperation.render.id else { return false }
                let fail = lock.withLock { () -> Bool in
                    guard failuresLeft > 0 else { return false }
                    failuresLeft -= 1
                    return true
                }
                if fail {
                    ans(.failure(.resourceLimit))
                    return true
                }
                return false
            }
        }
        defer { lock.withLock { intercept = nil } }
        var pixels = [UInt8](repeating: 0, count: 16)
        XCTAssertTrue(session.renderWaiting(frame: 1, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8, timeout: 2))
        XCTAssertEqual(pixels[0], 1)

        lock.withLock {
            intercept = { req, ans in
                guard req.operation == LottieOperation.render.id else { return false }
                ans(.failure(.resourceLimit))
                return true
            }
        }
        let tDeadline = ProcessInfo.processInfo.systemUptime
        XCTAssertFalse(session.renderWaiting(frame: 2, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8, timeout: 0.08))
        let elapsed = ProcessInfo.processInfo.systemUptime - tDeadline
        XCTAssertGreaterThanOrEqual(elapsed, 0.06)
        XCTAssertLessThan(elapsed, 0.5)

        var lateReq: IsolatedHelperRequest?
        var lateAns: ((HeadlessIsolatedHelpers.Answer) -> Void)?
        lock.withLock {
            var holdLate = true
            intercept = { [unowned self] req, ans in
                guard req.operation == LottieOperation.render.id else { return false }
                let shouldHold = lock.withLock { () -> Bool in
                    guard holdLate else { return false }
                    holdLate = false
                    lateReq = req
                    lateAns = ans
                    return true
                }
                return shouldHold
            }
        }
        XCTAssertFalse(session.render(frame: 3, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8, timeout: 0.05))
        lock.withLock { intercept = nil }
        if let req = lock.withLock({ lateReq }), let ans = lock.withLock({ lateAns }) {
            serve(req, ans)
        }
        XCTAssertTrue(session.render(frame: 4, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8, timeout: 2))
        XCTAssertEqual(pixels[0], 4)

        final class SessionBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: LottieFrameSourceSession?
            func set(_ v: LottieFrameSourceSession?) { lock.withLock { value = v } }
            func get() -> LottieFrameSourceSession? { lock.withLock { value } }
        }

        let bgSession = SessionBox()
        let openedOnBg = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            bgSession.set(LottieFrameSourceSession(
                source: source,
                descriptor: FrameSourceDescriptor(contentId: "s5/main"),
                data: Data("animation-main-guard".utf8),
                cache: true,
                allowMainThread: false
            ))
            openedOnBg.signal()
        }
        XCTAssertEqual(openedOnBg.wait(timeout: .now() + 2), .success)
        let mainGuarded = try XCTUnwrap(bgSession.get())
        let rendersBeforeMain = lock.withLock { renderCount }
        let tMain = ProcessInfo.processInfo.systemUptime
        XCTAssertFalse(mainGuarded.render(frame: 0, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8, timeout: 5))
        XCTAssertFalse(mainGuarded.renderWaiting(frame: 0, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8, timeout: 5))
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - tMain, 0.05)
        XCTAssertEqual(lock.withLock { renderCount }, rendersBeforeMain)

        let cachedOnBg = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var buf = [UInt8](repeating: 0, count: 16)
            _ = mainGuarded.render(frame: 0, pixels: &buf, width: 2, height: 2, bytesPerRow: 8, timeout: 2)
            cachedOnBg.signal()
        }
        XCTAssertEqual(cachedOnBg.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(mainGuarded.render(frame: 0, pixels: &pixels, width: 2, height: 2, bytesPerRow: 8, timeout: 5))

        let bytesBefore = source.pendingLoadCounts.bytes
        let resolveEntered = DispatchSemaphore(value: 0)
        let resolveRelease = DispatchSemaphore(value: 0)
        source.resolve("late") { _ in
            resolveEntered.signal()
            _ = resolveRelease.wait(timeout: .now() + 2)
            return FrameSourceResolved(descriptor: FrameSourceDescriptor(contentId: "late/pic")) { done in
                done(FrameSourceLoaded(data: Data("animation-late".utf8)))
                return nil
            }
        }
        source.open("late.pic")
        XCTAssertEqual(resolveEntered.wait(timeout: .now() + 2), .success)
        source.close("late.pic")
        resolveRelease.signal()

        let loadEntered = DispatchSemaphore(value: 0)
        let loadRelease = DispatchSemaphore(value: 0)
        let loadReg = try XCTUnwrap(source.register(FrameSourceDescriptor(contentId: "s5/closeload")) { done in
            loadEntered.signal()
            DispatchQueue.global().async {
                _ = loadRelease.wait(timeout: .now() + 2)
                done(FrameSourceLoaded(data: Data("animation-closeload".utf8)))
            }
            return nil
        })
        source.open(loadReg.key)
        XCTAssertEqual(loadEntered.wait(timeout: .now() + 2), .success)
        source.close(loadReg.key)
        loadRelease.signal()
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(source.pendingLoadCounts.resolved, 0)
        XCTAssertEqual(source.pendingLoadCounts.bytes, bytesBefore)
        withExtendedLifetime(loadReg) {}
    }
}
