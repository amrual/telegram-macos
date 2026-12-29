import Foundation
@testable import LoomCore
@testable import LoomUI

final class NewsTrackpadSurface: LoomViewSurface {
    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { .zero }
        func imageSize(_ element: Element) -> CGSize { .zero }
    }

    let session: LoomLayoutSession
    var inputCaptureHint: String?
    var clock: TimeInterval = 0
    weak var view: LoomView?
    private(set) weak var received: AnyObject?
    private weak var touched: Element?
    private var glide: (scroll: Element, plan: LoomGlidePlan, offset: CGFloat)?
    private var isMoving = false

    init(_ request: LoomViewSurfaceRequest) {
        session = LoomLayoutSession(document: request.document, state: request.state, measurer: Measurer(), environment: request.environment,
                                    libraries: request.context.libraries, trust: request.trust, maximumElements: request.context.maximumElements, visibleRowsOnly: request.context.virtualizesLists)
    }

    func wear(_ theme: LoomTheme) {}
    func isGliding(_ element: Element) -> Bool { glide?.scroll === element }

    func stopGlide(of element: Element) {
        if !isMoving, isGliding(element) { endGlide() }
    }

    func scroll(_ event: LoomInputEvent, at point: CGPoint) -> Bool {
        received = event
        return true
    }

    func stepGlide() {
        guard let (scroll, plan, offset) = glide else { return }
        let shifted = plan.translated(by: scroll.scrollOffset.y - offset, maxY: scroll.maxScrollOffset)
        move(scroll, to: shifted.offset(at: clock))
        glide = (scroll, shifted, scroll.scrollOffset.y)
        if clock >= shifted.finish { endGlide() }
    }

    private func touch(_ scroll: Element) {
        guard touched == nil else { return }
        touched = scroll
        view?.liveScrolled(scroll, started: true)
    }

    private func endGlide() {
        guard let scroll = glide?.scroll else { return }
        glide = nil
        view?.liveScrolled(scroll, started: false)
    }

    private func move(_ scroll: Element, to offset: CGFloat) {
        isMoving = true
        view?.scrollByUser(scroll, by: offset - scroll.scrollOffset.y)
        isMoving = false
    }
}
