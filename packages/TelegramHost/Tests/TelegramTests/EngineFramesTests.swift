import LoomUI
import PlatformServices
@testable import TelegramStart
import XCTest

final class EngineFramesTests: XCTestCase {
    private final class Source: FrameSourceProviding {
        weak var sink: FrameSourceSink?
        var opened: [String] = [], closed: [String] = [], asked: [UInt64] = []

        func register(_ descriptor: FrameSourceDescriptor, load: @escaping FrameSourceLoader) -> FrameSourceRegistration? { nil }
        func resolve(_ prefix: String, _ resolver: @escaping (String) -> FrameSourceResolved?) {}
        func open(_ key: String) { opened.append(key) }
        func frames(_ request: UInt64, key: String, first: Int, count: Int, step: Int, width: Int32, height: Int32) { asked.append(request) }
        func close(_ key: String) { closed.append(key) }
        func attach(_ sink: FrameSourceSink?) { self.sink = sink }
    }

    private final class Answers {
        var infos: [LoomFrameInfo?] = [], frames: [LoomFrameBytes?] = []
    }

    private let source = Source()
    private let answers = Answers()
    private lazy var link = EngineFrames(source)

    private func open(_ key: String) { link.open(key) { [answers] in answers.infos.append($0) } }
    private func ask(_ key: String) { link.frames(key, first: 0, count: 1, step: 1, width: 1, height: 1) { [answers] in answers.frames.append($0) } }

    func testEachRequestGetsItsOwnAnswerOnce() throws {
        open("a")
        source.sink?.opened("a", info: FrameSourceInfo(width: 512, height: 256, frames: 30, rate: 60, tintable: true))
        source.sink?.opened("a", info: FrameSourceInfo(width: 1, height: 1, frames: 1, rate: 1, tintable: false))
        let info = try XCTUnwrap(XCTUnwrap(answers.infos.first))
        XCTAssertEqual([info.width, info.height, info.frames, info.rate], [512, 256, 30, 60])
        XCTAssertTrue(info.tintable)
        XCTAssertEqual(answers.infos.count, 1)

        ask("a")
        ask("a")
        for request in source.asked.reversed() { source.sink?.frames(request, pixels: FrameSourcePixels(rowBytes: 4, bytes: Data([UInt8(request), 0, 0, 255]))) }
        XCTAssertEqual(answers.frames.map { $0?.data.first }, source.asked.reversed().map { UInt8($0) })
    }

    func testAFailureIsAnswered() {
        open("unknown")
        source.sink?.openFailed("unknown", reason: .unknownKey)
        open("endless")
        source.sink?.opened("endless", info: FrameSourceInfo(width: 1, height: 1, frames: nil, rate: 1, tintable: false))
        ask("lost")
        source.sink?.framesFailed(source.asked[0], reason: .helperLost)
        XCTAssertEqual(answers.infos.map { $0 == nil }, [true, true])
        XCTAssertEqual(answers.frames.map { $0 == nil }, [true])
        XCTAssertEqual(source.closed, ["unknown", "endless"])
        link.close("unknown")
        XCTAssertEqual(source.closed, ["unknown", "endless"])
    }

    func testAClosedKeyIsNotAnsweredAndOpensAgain() {
        open("a")
        ask("a")
        ask("b")
        link.close("a")
        source.sink?.openFailed("a", reason: .loadFailed)
        for request in source.asked { source.sink?.framesFailed(request, reason: .loadFailed) }
        XCTAssertEqual([answers.infos.count, answers.frames.count], [0, 1])
        XCTAssertEqual(source.closed, ["a"])

        open("a")
        source.sink?.openFailed("a", reason: .loadFailed)
        XCTAssertEqual(source.opened, ["a", "a"])
        XCTAssertEqual(answers.infos.count, 1)
        XCTAssertEqual(source.closed, ["a", "a"])
    }

    func testFramesAskedWhileTheirKeyOpensAreAnswered() {
        let info = FrameSourceInfo(width: 1, height: 1, frames: 1, rate: 1, tintable: false)
        open("a")
        link.close("a")
        open("a")
        source.sink?.opened("a", info: info)
        ask("a")
        XCTAssertEqual(source.asked.count, 1)
        source.sink?.opened("a", info: info)
        XCTAssertEqual(answers.infos.count, 1)
        source.sink?.frames(source.asked[0], pixels: FrameSourcePixels(rowBytes: 4, bytes: Data([1, 0, 0, 255])))
        XCTAssertEqual(answers.frames.map { $0?.data.first }, [1])
    }

    func testAKeyOpenedTwiceIsClosedByOneClose() {
        open("a")
        open("a")
        link.close("a")
        XCTAssertEqual(source.opened.count, source.closed.count)
    }
}
