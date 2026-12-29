import IsolatedBulk
@testable import LottieRenderCore
@testable import LottieRenderXPC
import PlatformServices
import XCTest

final class LottieRenderFailureTests: XCTestCase {
    func testAByteOnlyBackendDeclinesTheSurfaceType() {
        let helpers = HeadlessIsolatedHelpers(carriesAttachments: false)
        let service = IsolatedTransport(helper: .lottieRender, backend: helpers, frameSurface: XPCFrameSurface.self)
        XCTAssertNil(service.frameSurface)
    }

    func testRepeatedLossesStopTheHelperForTheMinute() throws {
        let helpers = HeadlessIsolatedHelpers()
        let name = IsolatedHelper.lottieRender.name
        let lock = NSLock()
        var nextID: Int64 = 100
        var crashOpen = false
        helpers.handle(name) { request, answer in
            guard let payload = LottieOperation(request.operation).flatMap({ LottiePayload($0, body: request.payload) }) else {
                return answer(.failure(.malformedInput))
            }
            switch payload {
            case .open:
                if lock.withLock({ crashOpen }) { return answer(.crash) }
                let id = lock.withLock { () -> Int64 in
                    nextID += 1
                    return nextID
                }
                answer(.reply(LottieOpenReply(id: id, start: 0, end: 30, fps: 30, width: 64, height: 64)!.encode()))
            default:
                answer(.reply(Data()))
            }
        }
        let service = IsolatedTransport(helper: .lottieRender, backend: helpers, frameSurface: XPCFrameSurface.self)
        let client = LottieIsolatedClient { service }
        let limit = IsolatedHelper.lottieRender.limits.maximumLossesPerMinute
        func open(_ label: String) -> Result<LottieIsolatedAnimation, IsolatedServiceError> {
            let done = DispatchSemaphore(value: 0)
            var out: Result<LottieIsolatedAnimation, IsolatedServiceError> = .failure(.unavailable)
            client.open(Data(label.utf8)) {
                out = $0
                done.signal()
            }
            _ = done.wait(timeout: .now() + 5)
            return out
        }
        lock.withLock { crashOpen = true }
        for index in 0 ..< limit {
            guard case .failure(.connectionLost) = open("loss-\(index)") else { return XCTFail("round \(index)") }
        }
        XCTAssertEqual(helpers.launchCount(of: name), limit)
        guard case .failure(.unavailable) = open("blocked-by-rate") else { return XCTFail("expected unavailable") }
        XCTAssertEqual(helpers.launchCount(of: name), limit)
        XCTAssertFalse(client.isPoisoned(LottieIsolatedClient.policyKey(for: Data("blocked-by-rate".utf8))))
    }

    func testInstallKeepsOnePoolSoItsBlocksSurvive() {
        let first = LottieRenderPool.install()
        first.client.recordCulprit(-1, "test")
        XCTAssertTrue(LottieRenderPool.install() === first && LottieRenderPool.shared === first)
        XCTAssertTrue(LottieRenderPool.shared?.client.hasTerminalFailure(-1) == true)
    }
}
