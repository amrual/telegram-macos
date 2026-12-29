import Colors
import Foundation
import LoomCore
import LoomUI
import PlatformServices
import SwiftSignalKit
import TelegramCore
import TelegramTheme
import TelegramUtils
import XCTest

final class EmojiFramesTests: XCTestCase {
    private final class StubSource: FrameSourceProviding {
        var descriptors: [FrameSourceDescriptor] = []
        var uniqueCount = 0
        var active = 0
        var cancelled = 0
        private var keys: [FrameSourceDescriptor: String] = [:]

        func register(_ descriptor: FrameSourceDescriptor, load: @escaping FrameSourceLoader) -> FrameSourceRegistration? {
            descriptors.append(descriptor)
            let key = keys[descriptor] ?? {
                uniqueCount += 1
                let next = "k\(uniqueCount)"
                keys[descriptor] = next
                return next
            }()
            active += 1
            return FrameSourceRegistration(key: key) { [weak self] in
                self?.active -= 1
                self?.cancelled += 1
            }
        }
        func resolve(_: String, _: @escaping (String) -> FrameSourceResolved?) {}
        func open(_: String) {}
        func frames(_: UInt64, key _: String, first _: Int, count _: Int, step _: Int, width _: Int32, height _: Int32) {}
        func close(_: String) {}
        func attach(_: FrameSourceSink?) {}
    }

    private func makeFile(id: Int64, mime: String = "application/x-tgsticker", name: String = "e.tgs",
                          dimensions: PixelDimensions? = nil, singleColor: Bool = false,
                          pack: StickerPackReference? = nil) -> TelegramMediaFile {
        var attributes: [TelegramMediaFileAttribute] = [
            .FileName(fileName: name),
            .CustomEmoji(isPremium: false, isSingleColor: singleColor, alt: "😀", packReference: pack),
        ]
        if let dimensions { attributes.append(.ImageSize(size: dimensions)) }
        let resource = CloudDocumentMediaResource(datacenterId: 1, fileId: id, accessHash: 1, size: 1, fileReference: nil, fileName: name)
        return TelegramMediaFile(fileId: EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: id), partialReference: nil,
                                 resource: resource, previewRepresentations: [], videoThumbnails: [],
                                 immediateThumbnailData: nil, mimeType: mime, size: 1, attributes: attributes,
                                 alternativeRepresentations: [])
    }

    func testSameFileFromTwoPlacesSharesKeyAndDescriptor() throws {
        let source = StubSource()
        let file = makeFile(id: 901, singleColor: true)
        let first = try XCTUnwrap(EmojiFrames.register(file: file, engine: nil, textColor: .black, source: source))
        let second = try XCTUnwrap(EmojiFrames.register(fileId: 901, file: file, engine: nil, textColor: .white, source: source))
        XCTAssertEqual(first.key, second.key)
        XCTAssertEqual(source.uniqueCount, 1)
        XCTAssertEqual(source.descriptors, Array(repeating: FrameSourceDescriptor(kind: .lottie, contentId: "emoji/901", tintable: true), count: 2))
        XCTAssertEqual(first.source(.loop), "frames:\(first.key):loop")
        XCTAssertEqual(second.source(.playCount(2)), "frames:\(second.key):once:count=2:end=first")
        first.cancel()
        second.cancel()
        XCTAssertEqual(source.active, 0)
        XCTAssertEqual(source.cancelled, 2)
    }

    func testPlayModeTable() {
        let table: [(EmojiFramePlayback, Bool, String)] = [
            (.loop, false, "loop"), (.loop, true, "still"), (.loopRange(2 ... 10), false, "loop:from=2:to=10"),
            (.once, false, "once:end=first"), (.onceEnd, false, "once:end=last"), (.toEnd(from: 5), false, "once:from=5:end=last"),
            (.toStart(from: 5), false, "once:end=first"), (.framesCount(1), false, "still"), (.framesCount(4), false, "once:to=3:end=last"),
            (.onceToFrame(7), false, "once:to=7:end=last"), (.playCount(2), false, "once:count=2:end=first"),
            (.playCount(0), false, "still"), (.still, false, "still"),
        ]
        for (playback, still, expected) in table { XCTAssertEqual(playback.mode(still: still), expected) }
    }

    func testFitRectPreservesAspectRatio() {
        let wide = makeFile(id: 902, dimensions: PixelDimensions(width: 100, height: 60))
        let tall = makeFile(id: 903, dimensions: PixelDimensions(width: 60, height: 100))
        XCTAssertEqual(EmojiFrames.fitRect(for: wide, in: CGRect(x: 0, y: 0, width: 20, height: 20)), CGRect(x: 0, y: 4, width: 20, height: 12))
        XCTAssertEqual(EmojiFrames.fitRect(for: tall, in: CGRect(x: 10, y: 5, width: 20, height: 20)), CGRect(x: 14, y: 5, width: 12, height: 20))
        XCTAssertEqual(EmojiFrames.fitRect(for: nil, in: CGRect(x: 0, y: 0, width: 24, height: 20)), CGRect(x: 2, y: 0, width: 20, height: 20))
    }

    func testTintRulesMatchFileAttributes() {
        let plain = makeFile(id: 910)
        let paint = makeFile(id: 911, singleColor: true)
        let template = makeFile(id: 912, pack: .id(id: 1269403972611866647, accessHash: 0))
        let status = makeFile(id: 913, pack: .iconStatusEmoji)
        let blue = PlatformColor(0x0000ff)
        let red = PlatformColor(0xff0000)
        XCTAssertFalse(EmojiFrames.isTintable(plain))
        XCTAssertTrue(EmojiFrames.isTintable(paint) && EmojiFrames.isTintable(template) && EmojiFrames.isTintable(status))
        XCTAssertNil(EmojiFrames.tintColor(for: plain, textColor: .black))
        XCTAssertEqual(EmojiFrames.tintColor(for: paint, textColor: .black), .black)
        XCTAssertEqual(EmojiFrames.tintColor(for: template, textColor: .black), .black)
        XCTAssertEqual(EmojiFrames.tintColor(for: status, textColor: .black, defaultStatusColor: blue), blue)
        XCTAssertEqual(EmojiFrames.tintColor(for: plain, textColor: .black, explicit: red), red)
    }

    func testExtractFramesDeduplicatesHidesSpoilersAndKeepsUnknownEntries() throws {
        let source = StubSource()
        let file = makeFile(id: 920, dimensions: PixelDimensions(width: 100, height: 60), singleColor: true)
        let layout = try XCTUnwrap(LoomHostTextLayout(
            lines: [], origins: [], size: CGSize(width: 120, height: 24), lineHeight: 20,
            string: "a b c d", paletteIdentity: 1, supported: true,
            spoilers: [(NSRange(location: 4, length: 1), CGRect(x: 40, y: 0, width: 20, height: 20))],
            emojis: [
                (NSRange(location: 0, length: 1), "e1", CGRect(x: 0, y: 0, width: 20, height: 20)),
                (NSRange(location: 2, length: 1), "e1", CGRect(x: 20, y: 0, width: 20, height: 20)),
                (NSRange(location: 4, length: 1), "e1", CGRect(x: 40, y: 0, width: 20, height: 20)),
                (NSRange(location: 6, length: 1), "avatar", CGRect(x: 60, y: 0, width: 20, height: 20)),
            ]
        ))
        var regs: [FrameSourceRegistration] = []
        var seen: [FrameSourceDescriptor: FrameSourceRegistration] = [:]
        let result = EmojiFrames.extractFrames(from: layout, engine: nil, registrations: &regs, seen: &seen,
                                               still: false, source: source) { id in
            id == "e1" ? EmojiFrameEntry(file: file, textColor: .black, mode: EmojiFramePlayback.playCount(2).mode()) : nil
        }
        XCTAssertEqual(result.layout.emojis.map(\.id), ["avatar"])
        XCTAssertEqual(result.emojis.count, 2)
        XCTAssertEqual(source.uniqueCount, 1)
        XCTAssertEqual(regs.count, 1)
        guard case let .record(first) = result.emojis[0] else { return XCTFail("Expected frame record") }
        XCTAssertEqual(first["k"], .string("k1"))
        XCTAssertEqual(first["m"], .string("once:count=2:end=first"))
        XCTAssertEqual(first["y"], .double(4))
        XCTAssertEqual(first["h"], .double(12))
        regs.forEach { $0.cancel() }
        XCTAssertEqual(source.active, 0)
    }

    func testLoadResolvedDeliversDelayedBytesAfterResolveCompletes() {
        let file = makeFile(id: 930, singleColor: true)
        let bytes = Data([0x1f, 0x8b, 0x08, 0x00])
        let done = expectation(description: "delayed fetch delivered")
        let deliveries = Atomic<[FrameSourceLoaded?]>(value: [])
        let cancel = EmojiFrames.loadResolved(
            resolve: {
                Signal { subscriber in
                    subscriber.putNext(file)
                    subscriber.putCompletion()
                    return EmptyDisposable
                }
            },
            fetch: { resolved, _ in
                XCTAssertEqual(resolved.fileId.id, 930)
                return Signal<Data, NoError> { subscriber in
                    let active = Atomic(value: true)
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                        if active.with({ $0 }) {
                            subscriber.putNext(bytes)
                            subscriber.putCompletion()
                        }
                    }
                    return ActionDisposable { _ = active.swap(false) }
                }
            },
            decode: { resolved, data in
                FrameSourceLoaded(data: data, tintable: EmojiFrames.isTintable(resolved))
            },
            deliver: { loaded in
                let count = deliveries.modify { list in
                    var next = list
                    next.append(loaded)
                    return next
                }.count
                if count == 1 { done.fulfill() }
            }
        )
        wait(for: [done], timeout: 2.0)
        Thread.sleep(forTimeInterval: 0.08)
        let results = deliveries.with { $0 }
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first??.data, bytes)
        XCTAssertEqual(results.first??.tintable, true)
        cancel()
    }

    func testLoadResolvedHandlesMissingEmptyAndCancel() {
        func runAndWait(_ resolve: @escaping () -> Signal<TelegramMediaFile?, NoError>,
                        fetch: @escaping (TelegramMediaFile, DisposableSet) -> Signal<Data, NoError>? = { _, _ in .complete() }) -> [FrameSourceLoaded?] {
            let done = expectation(description: "nil delivered")
            let deliveries = Atomic<[FrameSourceLoaded?]>(value: [])
            let cancel = EmojiFrames.loadResolved(
                resolve: resolve,
                fetch: fetch,
                decode: { _, data in FrameSourceLoaded(data: data, tintable: false) },
                deliver: { loaded in
                    let count = deliveries.modify { list in
                        var next = list
                        next.append(loaded)
                        return next
                    }.count
                    if count == 1 { done.fulfill() }
                }
            )
            wait(for: [done], timeout: 2.0)
            Thread.sleep(forTimeInterval: 0.03)
            cancel()
            return deliveries.with { $0 }
        }

        let nilResolve = runAndWait({ .single(nil) })
        XCTAssertEqual(nilResolve.count, 1)
        XCTAssertNil(nilResolve[0])

        let emptyResolve = runAndWait({ .complete() })
        XCTAssertEqual(emptyResolve.count, 1)
        XCTAssertNil(emptyResolve[0])

        let file = makeFile(id: 931)
        let emptyFetch = runAndWait({ .single(file) }, fetch: { _, _ in .complete() })
        XCTAssertEqual(emptyFetch.count, 1)
        XCTAssertNil(emptyFetch[0])

        let started = expectation(description: "fetch started")
        let disposed = expectation(description: "fetch disposed")
        let cancelledDeliveries = Atomic<Int>(value: 0)
        let cancel = EmojiFrames.loadResolved(
            resolve: { .single(file) },
            fetch: { _, _ in
                Signal<Data, NoError> { subscriber in
                    started.fulfill()
                    let active = Atomic(value: true)
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) {
                        if active.with({ $0 }) {
                            subscriber.putNext(Data([1, 2, 3]))
                            subscriber.putCompletion()
                        }
                    }
                    return ActionDisposable {
                        if active.swap(false) { disposed.fulfill() }
                    }
                }
            },
            decode: { _, data in FrameSourceLoaded(data: data, tintable: false) },
            deliver: { _ in _ = cancelledDeliveries.modify { $0 + 1 } }
        )
        wait(for: [started], timeout: 2.0)
        cancel()
        wait(for: [disposed], timeout: 2.0)
        Thread.sleep(forTimeInterval: 0.12)
        XCTAssertEqual(cancelledDeliveries.with { $0 }, 0)
    }
}
