import AppKit
import Foundation
import ImageIO
import PetBellCore
import XCTest

@testable import PetBell

final class CharacterTests: XCTestCase {
    private let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
        "role-" + UUID().uuidString, isDirectory: true)
    private var home: Home { Home(root: temp, env: [:]) }
    private var store: RoleStore { RoleStore(home) }
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temp)
    }

    /// Small transparent fixtures in real ImageIO formats.
    private func fixture(_ path: String, frames: Int = 1, width: Int = 96, height: Int = 96) throws -> URL {
        let url = temp.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let gif = path.lowercased().hasSuffix(".gif")
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let dest = try XCTUnwrap(
            CGImageDestinationCreateWithURL(
                url as CFURL, (gif ? "com.compuserve.gif" : "public.png") as CFString, frames, nil))
        for i in 0..<frames {
            context.setFillColor(CGColor(red: 0.8, green: CGFloat(i % 2), blue: 0, alpha: 1))
            context.fillEllipse(in: CGRect(x: 10 + i, y: 10, width: 48, height: 56))
            let props =
                gif
                ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.13 + Double(i) * 0.1]]
                : [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.13 + Double(i) * 0.1]]
            CGImageDestinationAddImage(
                dest, try XCTUnwrap(context.makeImage()), frames > 1 ? props as CFDictionary : nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }
    private func reject(_ url: URL, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await store.install(url, names: [])
            XCTFail("Unexpected import", file: file, line: line)
        } catch {}
    }

    func testSingleImageWorksAfterSourceMovesAndDefaultsCoverAllStates() async throws {
        let url = try fixture("酥饼.PNG")
        let role = try await store.install(url, names: ["酥饼", "酥饼 2"])
        try FileManager.default.moveItem(at: url, to: temp.appendingPathComponent("elsewhere.png"))
        XCTAssertEqual(role.name, "酥饼 3")
        XCTAssertEqual(role.count, 1)
        XCTAssertEqual(role.format, .image)
        XCTAssertTrue(role.canEdit)
        XCTAssertEqual(store.read(), [role])
        guard case .image(let local) = role.material(for: .resting) else { return XCTFail() }
        XCTAssertTrue(local.path.hasPrefix(store.root.path + "/"))
        let attrs = try FileManager.default.attributesOfItem(atPath: local.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try CharacterImages.decode(local, firstOnly: false).frames.first?.width, 96)
        for pose in PetPose.allCases {
            XCTAssertEqual(role.usesDefault(pose), pose != .resting)
            XCTAssertEqual(role.material(for: pose), .image(local))
        }
    }

    func testCircularFrameIsPerRoleAndLeavesOriginalMediaIntact() async throws {
        let url = try fixture("personal.png", width: 220, height: 90)
        let original = try await store.install(url, names: [])
        XCTAssertFalse(original.circular)
        let rounded = try store.frame(original, circular: true)
        XCTAssertTrue(rounded.circular)
        XCTAssertEqual(store.read(), [rounded])
        guard case .image(let copy) = rounded.material(for: .resting) else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: copy))
        let restored = try store.frame(rounded, circular: false)
        XCTAssertFalse(restored.circular)
        XCTAssertEqual(restored.material(for: .resting), original.material(for: .resting))
        XCTAssertThrowsError(try store.frame(.fallback, circular: true))
    }

    func testGIFAndAPNGPreserveFramesAndTiming() async throws {
        for filename in ["rabbit.gif", "sparrow.png"] {
            let url = try fixture(filename, frames: 3)
            let role = try await store.install(url, names: [])
            XCTAssertEqual(role.format, .animation)
            let sequence = try CharacterImages.decode(url, firstOnly: false)
            XCTAssertEqual(sequence.frames.count, 3)
            XCTAssertEqual(sequence.delays.first ?? 0, 0.13, accuracy: 0.02)
            XCTAssertEqual(sequence.delays.last ?? 0, 0.33, accuracy: 0.02)
            XCTAssertEqual(try CharacterImages.decode(url, firstOnly: true).frames.count, 1)
        }
    }

    func testFolderUsesAliasesAndIgnoresUnrelatedFilesAndNestedFolders() async throws {
        for file in [
            "IDLE.png", "Working.gif", "待确认.png", "完成.png", "error.png", "hello.png", "sleep.png",
            "inner/drag.png",
        ] {
            _ = try fixture("kit/" + file)
        }
        let dir = temp.appendingPathComponent("kit", isDirectory: true)
        try Data("ignored".utf8).write(to: dir.appendingPathComponent("note.txt"))
        let role = try await store.install(dir, names: [])
        XCTAssertEqual(role.count, 7)
        XCTAssertEqual(role.format, .actions)
        XCTAssertTrue(role.usesDefault(.dragging))
        XCTAssertFalse(role.usesDefault(.waiting))
        XCTAssertNotEqual(role.material(for: .cheering), role.material(for: .upset))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: store.root.appendingPathComponent(role.id).path)
                .count, 8)
    }

    func testActionReplacementRollbackAndResetPreserveOriginal() async throws {
        let idle = try fixture("one.png"), done = try fixture("done.gif", frames: 3)
        let original = try await store.install(idle, names: [])
        let upgraded = try await store.change(original, pose: .cheering, asset: done)
        XCTAssertEqual(upgraded.count, 2)
        XCTAssertEqual(upgraded.id, original.id)
        XCTAssertFalse(upgraded.usesDefault(.cheering))
        XCTAssertEqual(original.material(for: .resting), upgraded.material(for: .resting))
        let bad = temp.appendingPathComponent("broken.png")
        try Data("invalid".utf8).write(to: bad)
        do {
            _ = try await store.change(upgraded, pose: .cheering, asset: bad)
            XCTFail()
        } catch {}
        XCTAssertEqual(store.read(), [upgraded])
        guard case .image(let local) = upgraded.material(for: .cheering) else { return XCTFail() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.path))
        let reset = try await store.change(upgraded, pose: .cheering, asset: nil)
        XCTAssertEqual(reset, original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: done.path))
        do {
            _ = try await store.change(reset, pose: .resting, asset: nil)
            XCTFail()
        } catch {}
        let changed = try await store.change(reset, pose: .resting, asset: done)
        XCTAssertEqual(changed.format, .animation)
        XCTAssertEqual(store.read(), [changed])
        XCTAssertTrue(FileManager.default.fileExists(atPath: idle.path))
    }

    func testAtlasAndManifestAndInvalidCellDimensions() async throws {
        for rows in [9, 11] {
            let sheet = try fixture("kit\(rows)/atlas.png", width: 192, height: 26 * rows)
            let manifest = sheet.deletingLastPathComponent().appendingPathComponent("pet.json")
            try JSONSerialization.data(withJSONObject: ["displayName": "小鹿", "spritesheetPath": "atlas.png"])
                .write(to: manifest)
            let role = try await store.install(manifest, names: [])
            XCTAssertEqual(role.name, "小鹿")
            XCTAssertEqual(role.format, .sheet)
            XCTAssertEqual(role.count, 8)
            XCTAssertFalse(role.canEdit)
            for pose in PetPose.allCases {
                let seq = try await CharacterFrames.shared.sequence(sheet, sprite: true, pose: pose, cat: false)
                XCTAssertEqual(seq.frames.first?.width, 24)
                XCTAssertEqual(seq.frames.first?.height, 26)
                XCTAssertEqual(seq.frames.count, pose.atlasFrames.count)
            }
        }
        await reject(try fixture("bad/spritesheet.png", width: 192, height: 260))
        XCTAssertEqual(store.read().count, 2)
    }

    @MainActor func testCleanInstallStartsAnimatedWithoutPersonalFiles() async throws {
        let suite = "petbell.tests." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let media = Assets.locate(nil, home: home)
        XCTAssertNil(media)
        let box = Wardrobe(home, media: media, defaults: prefs)
        let packs = Assets.resources.appendingPathComponent("精品角色")
        let rendered = RoleStore.directory(packs)
        XCTAssertEqual(box.activeID, rendered ? "gemini" : "orange")
        XCTAssertEqual(box.selectedID, box.activeID)
        XCTAssertEqual(box.active.name, rendered ? "小紫" : "橘子团")
        XCTAssertEqual(box.active.count, PetPose.allCases.count)
        XCTAssertNil(prefs.object(forKey: "characterID"))
        if rendered {
            XCTAssertEqual(BundledRole.allCases.map(\.name), ["小紫", "橘子团", "薄荷啾", "斧头仔", "月铃喵", "大肥鱼"])
            for (id, name) in [
                ("gemini", "小紫"), ("orange", "橘子团"), ("mint", "薄荷啾"), ("jelly", "斧头仔"), ("luna", "月铃喵"),
                ("fish", "大肥鱼"),
            ] {
                let role = try XCTUnwrap(box.roles.first { $0.id == id })
                XCTAssertEqual(role.name, name)
                XCTAssertEqual(role.origin, "内置 · 精品级")
                XCTAssertFalse(role.owned)
                XCTAssertFalse(role.canEdit)
                let image = await CharacterFrames.shared.thumbnail(role)
                XCTAssertNotNil(image)
                for pose in PetPose.allCases {
                    guard case let .movies(urls, wide) = role.material(for: pose) else { return XCTFail() }
                    XCTAssertTrue(wide)
                    XCTAssertFalse(role.usesDefault(pose))
                    let first = try XCTUnwrap(urls.first)
                    _ = try await CharacterImages.poster(first)
                }
            }
            box.select("mint")
            XCTAssertEqual(box.activeID, "gemini")
            box.use("mint")
            XCTAssertEqual(Wardrobe(home, media: nil, defaults: prefs).activeID, "mint")
            box.select("jelly")
            XCTAssertEqual(box.activeID, "mint")
            box.use("jelly")
            XCTAssertEqual(Wardrobe(home, media: nil, defaults: prefs).active.name, "斧头仔")
            box.select("luna")
            XCTAssertEqual(box.activeID, "jelly")
            box.use("luna")
            XCTAssertEqual(Wardrobe(home, media: nil, defaults: prefs).active.name, "月铃喵")
            box.use("fish")
            XCTAssertEqual(Wardrobe(home, media: nil, defaults: prefs).active.name, "大肥鱼")
            box.use("orange")
            XCTAssertEqual(Wardrobe(home, media: nil, defaults: prefs).activeID, "orange")
            box.use("gemini")
            XCTAssertEqual(Wardrobe(home, media: temp, defaults: prefs).activeID, "gemini")
        } else {
            for pose in PetPose.allCases {
                guard case let .sheet(url) = box.active.material(for: pose) else { return XCTFail() }
                let seq = try await CharacterFrames.shared.sequence(url, sprite: true, pose: pose, cat: true)
                XCTAssertGreaterThan(seq.frames.count, 1)
            }
        }
        XCTAssertFalse(box.roles.contains { $0.id == "fallback" || $0.name == "伴铃图标" })
        XCTAssertEqual(Assets.fallbackName, "小紫")
        XCTAssertEqual(Assets.fallbackImage?.width, 512)
        box.use("fallback")
        XCTAssertEqual(box.activeID, box.defaultRole.id)
        prefs.set("fallback", forKey: "characterID")
        let reopened = Wardrobe(home, media: nil, defaults: prefs)
        XCTAssertEqual(reopened.activeID, box.defaultRole.id)
        XCTAssertEqual(prefs.string(forKey: "characterID"), box.defaultRole.id)
    }

    @MainActor func testOriginalFishIsShownOnlyOnceAndModifiedMediaStaysIndependent() throws {
        let suite = "petbell.tests." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let packs = Assets.resources.appendingPathComponent("精品角色")
        let local = home.support.appendingPathComponent("Media")
        let source = Assets.resources.appendingPathComponent("Fish")
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: local, withIntermediateDirectories: true)
        for name in Set(PetPose.allCases.flatMap(\.names)) {
            try fileManager.copyItem(
                at: source.appendingPathComponent(name + ".mov"),
                to: local.appendingPathComponent(name + ".mov"))
        }
        guard RoleStore.directory(packs) else {
            XCTAssertEqual(Wardrobe(home, media: local, defaults: prefs).activeID, "legacy")
            return
        }
        let initial = Wardrobe(home, media: local, defaults: prefs)
        XCTAssertEqual(initial.roles.filter { $0.name == "大肥鱼" }.map(\.id), ["fish"])
        XCTAssertEqual(initial.activeID, "gemini")
        for previous in ["legacy", "local-media"] {
            prefs.set(previous, forKey: "characterID")
            let migrated = Wardrobe(home, media: local, defaults: prefs)
            XCTAssertEqual(migrated.activeID, "fish")
            XCTAssertEqual(prefs.string(forKey: "characterID"), "fish")
            XCTAssertEqual(migrated.active.origin, "内置 · 精品级")
        }
        let original = local.appendingPathComponent("写代码.mov")
        var bytes = try Data(contentsOf: original)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: original)
        prefs.set("legacy", forKey: "characterID")
        let custom = Wardrobe(home, media: local, defaults: prefs)
        XCTAssertEqual(custom.activeID, "legacy")
        XCTAssertEqual(custom.roles.filter { $0.name == "大肥鱼" }.count, 2)
        XCTAssertEqual(custom.active.origin, "本地视频")
    }

    @MainActor func testGeminiImportAndBundledRoleKeepSeparateSelections() async throws {
        let suite = "petbell.tests." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let imported = try await store.install(fixture("小紫.png"), names: [])
        prefs.set(imported.id, forKey: "characterID")
        let box = Wardrobe(home, media: nil, defaults: prefs)
        XCTAssertEqual(box.activeID, imported.id)
        XCTAssertEqual(box.active.name, "小紫")
        XCTAssertTrue(box.active.owned)
        if RoleStore.directory(Assets.resources.appendingPathComponent("精品角色")) {
            XCTAssertEqual(box.roles.filter { $0.name == imported.name }.count, 2)
            box.use("gemini")
            let reopened = Wardrobe(home, media: nil, defaults: prefs)
            XCTAssertEqual(reopened.activeID, "gemini")
            XCTAssertFalse(reopened.active.owned)
            XCTAssertTrue(reopened.roles.contains { $0.id == imported.id && $0.owned })
            reopened.use(imported.id)
            reopened.select(imported.id)
            reopened.remove(reopened.selected)
            XCTAssertNil(reopened.issue)
            XCTAssertEqual(reopened.activeID, "gemini")
            XCTAssertEqual(reopened.selectedID, "gemini")
            XCTAssertEqual(prefs.string(forKey: "characterID"), "gemini")
        }
    }

    func testWebPManifestImportDoesNotRequirePrivateResources() async throws {
        // Lossless 192 x 234 all-black WebP, 8 x 9 cells.
        let bytes = try XCTUnwrap(
            Data(base64Encoded: "UklGRiQAAABXRUJQVlA4TBgAAAAvv0A6AAcQEf0PEEjarH/+7Y/of3L/fQ8="))
        try bytes.write(to: temp.appendingPathComponent("sample.webp"))
        let manifest = temp.appendingPathComponent("pet.json")
        try JSONSerialization.data(withJSONObject: ["displayName": "测试图集", "spritesheetPath": "sample.webp"])
            .write(to: manifest)
        let role = try await store.install(manifest, names: [])
        XCTAssertEqual(role.format, .sheet)
        XCTAssertEqual(role.name, "测试图集")
    }

    func testBundledOrangeSleepCycle() async throws {
        let orange = Assets.resources.appendingPathComponent("Orange.png")
        let seq = try await CharacterFrames.shared.sequence(orange, sprite: true, pose: .sleepy, cat: true)
        XCTAssertEqual(seq.frames.count, 6)
        XCTAssertEqual(seq.frames.first?.height, 208)
    }

    func testRejectsPathsLinksPlaylistsAndCorruptFoldersWithoutPartialImport() async throws {
        let picture = try fixture("real.png")
        let folder = temp.appendingPathComponent("kit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = folder.appendingPathComponent("pet.json")
        for file in ["../real.png", picture.path, "https://invalid.example/x.png", "a\\b.png"] {
            try JSONSerialization.data(withJSONObject: ["spritesheetPath": file]).write(to: manifest)
            await reject(folder)
        }
        let link = temp.appendingPathComponent("fake.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: picture)
        await reject(link)
        await reject(try XCTUnwrap(URL(string: "https://invalid.example/picture.png")))
        let video = temp.appendingPathComponent("playlist.mov")
        try Data("#EXTM3U\nhttps://invalid.example/file".utf8).write(to: video)
        await reject(video)
        let empty = temp.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        await reject(empty)
        _ = try fixture("rollback/resting.png")
        let broken = temp.appendingPathComponent("rollback/waiting.gif")
        try Data([1, 2]).write(to: broken)
        await reject(broken.deletingLastPathComponent())
        XCTAssertTrue(store.read().isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.root.path).isEmpty)
    }

    func testOversizeAndUnsafeRecord() async throws {
        let file = try fixture("oversize.png")
        let fd = try FileHandle(forWritingTo: file)
        try fd.truncate(atOffset: 32 * 1024 * 1024 + 1)
        try fd.close()
        await reject(file)
        let valid = try await store.install(fixture("saved.png"), names: [])
        guard case .imported(let folder, var record) = valid.source else { return XCTFail() }
        record.clips["resting"] = ["../other.png"]
        try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("role.json"))
        XCTAssertTrue(store.read().isEmpty)
        XCTAssertThrowsError(try store.rename(valid, to: "Oops"))
        XCTAssertThrowsError(try store.remove(valid))
    }

    func testOnlyManagedRecordsCanBeChangedOrRemoved() async throws {
        let file = try fixture("personal.png")
        let role = try await store.install(file, names: [])
        let latest = try store.rename(role, to: "  甜\u{202E}心  ")
        XCTAssertEqual(latest.name, "甜心")
        XCTAssertThrowsError(try store.rename(role, to: "stale"))
        XCTAssertThrowsError(try store.remove(.fallback))
        XCTAssertThrowsError(try store.remove(.legacy(temp)))
        XCTAssertThrowsError(try store.rename(latest, to: "\n"))
        XCTAssertThrowsError(try store.remove(role))
        let stash = temp.appendingPathComponent("TestTrash")
        try store.remove(latest) { url in try FileManager.default.moveItem(at: url, to: stash) }
        XCTAssertTrue(store.read().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stash.appendingPathComponent("role.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor func testWardrobeMigratesPreviewsAndPersistsWithoutAlteringNotificationSettings() async throws {
        let suite = "petbell.tests." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(false, forKey: "sounds")
        prefs.set(true, forKey: "confirmAlerts")
        prefs.set(201, forKey: "height")
        let box = Wardrobe(home, media: temp, defaults: prefs)
        XCTAssertEqual(box.activeID, "legacy")
        box.select("orange")
        XCTAssertEqual(box.activeID, "legacy")
        box.use("orange")
        let file = try fixture("random.png")
        await box.add([file])
        let id = box.selectedID
        XCTAssertNotEqual(id, box.activeID)
        XCTAssertEqual(box.activeID, "orange")
        box.use(id)
        box.rename(box.selected, to: "我家团子")
        let reopened = Wardrobe(home, media: temp, defaults: prefs)
        XCTAssertEqual(reopened.activeID, id)
        XCTAssertEqual(reopened.active.name, "我家团子")
        reopened.select("legacy")
        XCTAssertEqual(reopened.activeID, id)
        XCTAssertFalse(prefs.bool(forKey: "sounds"))
        XCTAssertTrue(prefs.bool(forKey: "confirmAlerts"))
        XCTAssertEqual(prefs.integer(forKey: "height"), 201)
        prefs.set("unavailable", forKey: "characterID")
        XCTAssertEqual(Wardrobe(home, media: temp, defaults: prefs).activeID, box.defaultRole.id)
        prefs.removeObject(forKey: "characterID")
        prefs.set(true, forKey: "fox")
        XCTAssertEqual(Wardrobe(home, media: temp, defaults: prefs).activeID, box.defaultRole.id)
    }

    @MainActor func testSwitchDuringPendingConfirmationDoesNotAcknowledgeOrDismissIt() async throws {
        let model = PetModel(home: home, preview: true)
        model.sounds = false
        model.test(.waiting)
        let id = try XCTUnwrap(model.balloon?.id)
        model.wardrobe.select("orange")
        model.wardrobe.pose = .cheering
        XCTAssertEqual(model.pose, .waiting)
        model.wardrobe.use("orange")
        XCTAssertEqual(model.pose, .waiting)
        XCTAssertEqual(model.balloon?.id, id)
        model.test(.completed)
        XCTAssertEqual(model.pose, .cheering)
        model.wardrobe.use(model.wardrobe.defaultRole.id)
        XCTAssertEqual(model.pose, .cheering)
        model.hideCurrent(ack: true)
        model.stop()
    }
}
