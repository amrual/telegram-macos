import LoomCore
import LoomUI
import XCTest
@testable import InputDataUI

final class LoomPopoverLifetimeTests: XCTestCase {
    private var windows: [Window] = []
    private var anchor: LoomView!

    override func setUp() {
        UITestBootstrap.install()
        windows = [0, 500].map {
            UITestBootstrap.window(400, 300, x: $0, titled: true)
        }
        anchor = LoomView(document: Document(nodes: [Node(kind: .spacer)]), context: LoomUIContext(theme: .light, localize: { $0 }), initialState: [:],
                          frame: NSRect(x: 100, y: 140, width: 40, height: 20), trust: .app)
        windows[0].contentView?.addSubview(anchor)
    }

    override func tearDown() {
        windows.forEach { LoomPopovers.closeAll(in: $0); $0.close() }
        (windows, anchor) = ([], nil)
    }

    private func open() throws -> LoomPopoverHandle {
        let handle = try show(LoomScreenHost(frame: NSRect(x: 0, y: 0, width: 120, height: 80)))
        XCTAssertTrue(handle.isActive)
        return handle
    }

    private func readyPanel(_ height: CGFloat = 80) -> LoomScreenHost {
        let panel = LoomScreenHost(frame: NSRect(x: 0, y: 0, width: 120, height: height))
        panel.readyOnce()
        return panel
    }

    private func show(_ panel: LoomScreenHost, edge: NSRectEdge? = nil, up: CGFloat = 0) throws -> LoomPopoverHandle {
        try XCTUnwrap(LoomPopovers.show(panel, in: anchor, rect: { NSRect(x: 0, y: 0, width: 40, height: 20) }, edge: edge, inset: NSPoint(x: 0, y: up), isStatic: true))
    }

    func testPopoverClosesWhenItsAnchorLeavesOrChangesWindow() throws {
        let removed = try open()
        anchor.removeFromSuperview()
        XCTAssertFalse(removed.isActive)
        windows[0].contentView?.addSubview(anchor)
        let moved = try open()
        windows[1].contentView?.addSubview(anchor)
        XCTAssertFalse(moved.isActive)
    }

    func testPopoverClosesWhenItsOwnWindowResizesOrCloses() throws {
        let resized = try open()
        windows[1].setContentSize(NSSize(width: 420, height: 320))
        XCTAssertTrue(resized.isActive)
        windows[0].setContentSize(NSSize(width: 420, height: 320))
        XCTAssertFalse(resized.isActive)
        let closed = try open()
        windows[0].close()
        XCTAssertFalse(closed.isActive)
    }

    func testPopoverStandsAboveOrBelowItsAnchorInEitherDirectionOfTheContent() throws {
        for replaced in [false, true] {
            #if os(macOS)
            if replaced {
                windows[0].contentView = LoomHostView(frame: windows[0].contentView?.bounds ?? .zero)
                windows[0].contentView?.addSubview(anchor)
                XCTAssertEqual(windows[0].contentView?.isFlipped, true)
            }
            #endif
            let content = try XCTUnwrap(windows[0].contentView)
            for (edge, up) in [(NSRectEdge.maxX, CGFloat(10)), (.maxY, -15)] {
                let panel = readyPanel(), handle = try show(panel, edge: edge, up: up)
                XCTAssertTrue(handle.isShown)
                let frame = panel.view.convert(panel.view.bounds, to: content)
                let top = content.isFlipped ? anchor.frame.minY - frame.minY : frame.maxY - anchor.frame.maxY
                XCTAssertEqual(top, up + 7 + (edge == .maxX ? 80 : 0), "\(edge) \(replaced)")
                handle.close(animated: false)
            }
        }
    }

    func testAPanelHigherThanItsWindowFitsAboveItsAnchorAndGetsItsHeightBack() throws {
        anchor.frame.origin.y = anchor.superview?.isFlipped == true ? 270 : 10
        let content = try XCTUnwrap(windows[0].contentView), panel = readyPanel(390), handle = try show(panel, edge: .maxX, up: 20)
        let frame = panel.view.convert(panel.view.bounds, to: content)
        XCTAssertTrue(content.bounds.contains(frame) && !frame.intersects(anchor.frame), "\(frame)")
        handle.close(animated: false)
        XCTAssertEqual(panel.frame.height, 390)
    }

    func testAnOpenPanelThatIsShownAgainStaysAtItsAnchor() throws {
        let content = try XCTUnwrap(windows[0].contentView)
        let panel = readyPanel(), handle = try show(panel, edge: .maxX, up: 10)
        let first = panel.view.convert(panel.view.bounds, to: content)
        for height in [CGFloat(80), 60] {
            panel.view.frame = NSRect(x: 0, y: 0, width: 120, height: height)
            XCTAssertTrue(try show(panel, edge: .maxX, up: 10) === handle)
            XCTAssertTrue(handle.isShown)
            let again = panel.view.convert(panel.view.bounds, to: content)
            XCTAssertEqual(again.size, CGSize(width: 120, height: height))
            XCTAssertEqual(again.minX, first.minX)
            XCTAssertEqual(content.isFlipped ? again.maxY : again.minY, content.isFlipped ? first.maxY : first.minY)
        }
    }

    func testClosedPopoverIsReleased() throws {
        weak var released: LoomPopoverHandle?
        try autoreleasepool {
            let handle = try open()
            released = handle
            handle.close(animated: false)
        }
        XCTAssertNil(released)
    }
}
