import AVFoundation
import AppKit
import PetBellCore
import XCTest

@testable import PetBell

final class CharacterMovieTests: XCTestCase {
    /// One second of silent, synthetic video, including phone-style orientation metadata.
    private func movie(_ url: URL, rotate: Bool) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 96, AVVideoHeightKey: 64,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        if rotate { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 64, ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 96, kCVPixelBufferHeightKey as String: 64,
            ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RoleError.video }
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        for i in 0..<12 {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            let frame = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            if let address = CVPixelBufferGetBaseAddress(frame) {
                memset(address, Int32(20 + 10 * i), CVPixelBufferGetBytesPerRow(frame) * 64)
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            var retries = 0
            while !input.isReadyForMoreMediaData && retries < 100 {
                try await Task.sleep(nanoseconds: 10_000_000)
                retries += 1
            }
            guard input.isReadyForMoreMediaData,
                adaptor.append(frame, withPresentationTime: CMTime(value: Int64(i), timescale: 12))
            else { throw writer.error ?? RoleError.video }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RoleError.video }
    }

    func testBundledPremiumRequiresAllClipsAndMatchesImportOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("premium-\(UUID())")
        let folder = root.appendingPathComponent("角色")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fixture.mp4")
        try await movie(source, rotate: false)
        let names = Set(PetPose.allCases.flatMap(\.names))
        XCTAssertEqual(names.count, 15)
        for name in names {
            try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(name + ".mov"))
        }
        let role = try XCTUnwrap(Companion.premium(id: "sample", name: "角色", in: root))
        XCTAssertEqual(role.count, 8)
        XCTAssertEqual(role.format, .actions)
        for (pose, count) in zip(PetPose.allCases, [3, 5, 2, 1, 1, 2, 1, 1]) {
            guard case let .movies(files, wide) = role.material(for: pose) else { return XCTFail() }
            XCTAssertTrue(wide)
            XCTAssertEqual(files.count, count)
            var expected: [String] = []
            for name in pose.names where !expected.contains(name) { expected.append(name) }
            XCTAssertEqual(files.map { $0.deletingPathExtension().lastPathComponent }, expected)
        }
        let missing = folder.appendingPathComponent("点击回应-开心跃动.mov")
        try FileManager.default.removeItem(at: missing)
        XCTAssertNil(Companion.premium(id: "sample", name: "角色", in: root))
        try FileManager.default.createSymbolicLink(at: missing, withDestinationURL: source)
        XCTAssertNil(Companion.premium(id: "sample", name: "角色", in: root))
    }

    @MainActor func testBuiltInPreviewsAndUnavailableVideoNeverShowBell() async throws {
        let packs = Assets.resources.appendingPathComponent("精品角色")
        let view = MediaView(frame: NSRect(x: 0, y: 0, width: 168, height: 168))
        defer { view.suspend() }
        var fallback: Bool?
        view.onFallback = { fallback = $0 }
        if RoleStore.directory(packs) {
            for entry in BundledRole.allCases {
                let role = try XCTUnwrap(Companion.premium(id: entry.rawValue, name: entry.name, in: packs))
                for pose in PetPose.allCases {
                    fallback = nil
                    view.set(pose, role: role, snapshot: true)
                    for _ in 0..<100 where fallback == nil {
                        try await Task.sleep(nanoseconds: 20_000_000)
                    }
                    XCTAssertEqual(fallback, false, "\(entry.name) \(pose.title)")
                    XCTAssertNotNil(view.painting.contents)
                }
            }
        }
        fallback = nil
        let broken = Companion(id: "missing", name: "已失效", source: .premium([:]))
        view.set(.resting, role: broken, snapshot: true)
        XCTAssertEqual(fallback, true)
        let shown = try XCTUnwrap(view.painting.contents as! CGImage?)
        XCTAssertTrue(shown === Assets.fallbackImage)
        XCTAssertEqual(shown.width, 512)
        XCTAssertEqual(shown.height, 512)
    }

    @MainActor func testPremiumWaveSnapshotShowsGestureAtSmallAndLargeSizes() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wave-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try await movie(file, rotate: false)
        let role = Companion(id: "example", name: "测试", source: .premium([.wave: [file]]))
        let neutral = try await CharacterImages.poster(file)
        let first = try XCTUnwrap(neutral.dataProvider?.data)
        for side: CGFloat in [98, 168, 268] {
            let view = MediaView(frame: NSRect(x: 0, y: 0, width: side, height: side))
            defer { view.suspend() }
            var fallback: Bool?
            view.onFallback = { fallback = $0 }
            view.set(.wave, role: role, snapshot: true)
            for _ in 0..<80 where fallback == nil {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            XCTAssertEqual(fallback, false)
            let image = try XCTUnwrap(view.painting.contents as! CGImage?)
            let pixels = try XCTUnwrap(image.dataProvider?.data)
            XCTAssertFalse(CFEqual(first, pixels), "Short gesture resolved to neutral frame zero")
            XCTAssertEqual(view.painting.bounds.height, side, accuracy: 0.1)
            XCTAssertEqual(view.painting.bounds.width, side * 16 / 9, accuracy: 0.1)
        }
    }

    @MainActor func testPortraitAndLandscapeMovieImportsRemainPlayable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "movietest-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RoleStore(Home(root: root, env: [:]))
        for rotate in [false, true] {
            let url = root.appendingPathComponent(rotate ? "portrait.mp4" : "landscape.mp4")
            try await movie(url, rotate: rotate)
            let role = try await store.install(url, names: [])
            try FileManager.default.removeItem(at: url)
            XCTAssertEqual(role.format, .movie)
            guard case let .movies(files, wide) = role.material(for: .waiting) else { return XCTFail() }
            XCTAssertFalse(wide)
            let copy = try XCTUnwrap(files.first)
            let image = try await CharacterImages.poster(copy)
            XCTAssertEqual(image.width, rotate ? 64 : 96)
            XCTAssertEqual(image.height, rotate ? 96 : 64)
            XCTAssertTrue(role.usesDefault(.waiting))
            let rotation = await CharacterImages.orientation(copy)
            XCTAssertEqual(abs(rotation.b), rotate ? 1 : 0, accuracy: 0.001)
            let view = MediaView(frame: NSRect(x: 0, y: 0, width: 192, height: 192))
            var failed = false
            view.onFallback = { failed = $0 }
            view.set(.waiting, role: role)
            for _ in 0..<80 {
                if view.painting.contents != nil && (!rotate || abs(view.painting.affineTransform().b) == 1) {
                    break
                }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            XCTAssertFalse(failed)
            XCTAssertNotNil(view.painting.contents)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                XCTAssertEqual(abs(view.painting.affineTransform().b), rotate ? 1 : 0, accuracy: 0.001)
            }
            view.set(.resting, role: .fallback)
            XCTAssertEqual(view.painting.affineTransform(), .identity)
            view.suspend()
        }
        XCTAssertEqual(store.read().count, 2)
    }
}
