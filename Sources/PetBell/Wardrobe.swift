import AppKit
import PetBellCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Wardrobe: ObservableObject {
    private let store: RoleStore
    private let defaults: UserDefaults?
    let defaultRole: Companion
    @Published private(set) var roles: [Companion]
    @Published private(set) var activeID: String
    @Published private(set) var selectedID: String
    @Published private(set) var progress: String?
    @Published var issue: String?
    @Published var pose: PetPose = .resting
    @Published var paused = false
    @Published var occluded = false
    var onChange: (() -> Void)?
    weak var window: NSWindow?

    var active: Companion { roles.first { $0.id == activeID } ?? defaultRole }
    var selected: Companion { roles.first { $0.id == selectedID } ?? active }
    var busy: Bool { progress != nil }
    private var names: Set<String> { Set(roles.map(\.name)) }

    init(_ home: Home, media: URL?, defaults p: UserDefaults?, readLibrary: Bool = true) {
        store = RoleStore(home)
        defaults = p
        var list: [Companion] = []
        let packs = Assets.resources.appendingPathComponent("精品角色", isDirectory: true)
        let orange = Assets.resources.appendingPathComponent("Orange.png")
        for entry in BundledRole.allCases {
            if let character = Companion.premium(id: entry.rawValue, name: entry.name, in: packs) {
                list.append(character)
            } else if entry == .orange, FileManager.default.isReadableFile(atPath: orange.path) {
                list.append(Companion(id: entry.rawValue, name: entry.name, source: .bundled(orange)))
            }
        }
        // Unrendered development trees retain the orange sprite sheet.
        let initial =
            list.first { $0.id == BundledRole.initial.rawValue }
            ?? list.first { $0.id == BundledRole.orange.rawValue } ?? .fallback
        defaultRole = initial
        let hasFish = list.contains { $0.id == BundledRole.fish.rawValue }
        var migrated = Set<String>()
        func addLibrary(_ url: URL, primary: Bool) {
            let role = Companion.legacy(url, primary: primary)
            if hasFish && Assets.matchesFish(url, in: packs) {
                migrated.insert(role.id)
            } else {
                list.append(role)
            }
        }
        if let media { addLibrary(media, primary: true) }
        let local = home.support.appendingPathComponent("Media")
        if readLibrary, let media, media.standardizedFileURL.path != local.standardizedFileURL.path,
            Assets.valid(local)
        {
            addLibrary(local, primary: false)
        }
        if readLibrary { list.append(contentsOf: store.read()) }
        roles = list
        // Migrate saved selections without changing independent imports or customized media.
        let saved = p?.string(forKey: "characterID")
        let chosen: String
        if let saved, list.contains(where: { $0.id == saved }) {
            chosen = saved
        } else if let saved, hasFish,
            migrated.contains(saved) || (media == nil && saved == "legacy") || saved == "local-media"
        {
            chosen = BundledRole.fish.rawValue
            p?.set(chosen, forKey: "characterID")
        } else if saved == nil, p?.bool(forKey: "fox") != true,
            list.contains(where: { $0.id == "legacy" })
        {
            chosen = "legacy"
        } else {
            chosen = initial.id
            if saved == "fallback" || (saved == nil && p?.bool(forKey: "fox") == true) {
                p?.set(chosen, forKey: "characterID")
            }
        }
        activeID = chosen
        selectedID = chosen
    }

    func select(_ id: String) {
        guard roles.contains(where: { $0.id == id }) else { return }
        selectedID = id
        pose = .resting
        paused = false
    }

    /// Previewing a role never touches the live task pose or changes the saved preference.
    func use(_ id: String) {
        guard !busy, roles.contains(where: { $0.id == id }) else { return }
        activeID = id
        defaults?.set(id, forKey: "characterID")
        onChange?()
    }

    func choose(replacing action: PetPose? = nil) {
        guard !busy, let window, window.attachedSheet == nil else { return }
        let role = selected
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = action == nil
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = action == nil
        panel.title = action.map { "更换「\($0.title)」素材" } ?? "导入角色"
        panel.prompt = action == nil ? "导入" : "更换"
        panel.message = action == nil ? "选择图片、动图、视频或角色文件夹。素材只保存在本机。" : "选择图片、动图或视频。只替换这个动作。"
        var types = RoleStore.types.compactMap { UTType(filenameExtension: $0) }
        if action == nil { types += [.folder, .json] }
        panel.allowedContentTypes = types
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK else { return }
            let urls = panel.urls
            Task {
                if let action, let file = urls.first {
                    await self.replace(role, pose: action, file: file)
                } else {
                    await self.add(urls)
                }
            }
        }
    }

    func add(_ urls: [URL]) async {
        guard !busy, !urls.isEmpty else { return }
        issue = nil
        defer { progress = nil }
        var failures: [String] = []
        for (index, url) in urls.prefix(RoleStore.maxCount).enumerated() {
            progress = urls.count == 1 ? "正在导入…" : "正在导入 \(index + 1) / \(min(urls.count,RoleStore.maxCount))"
            do {
                let role = try await store.install(url, names: names)
                roles.append(role)
                select(role.id)
            } catch {
                failures.append("\(shortLabel(url.lastPathComponent))\n\(error.localizedDescription)")
            }
        }
        if urls.count > RoleStore.maxCount { failures.append("一次最多导入 128 个角色。") }
        if !failures.isEmpty {
            issue =
                failures.prefix(3).joined(separator: "\n\n")
                + (failures.count > 3 ? "\n另有 \(failures.count-3) 个文件未导入。" : "")
        }
        onChange?()
    }

    private func update(_ changed: Companion) {
        guard let idx = roles.firstIndex(where: { $0.id == changed.id }) else { return }
        roles[idx] = changed
        onChange?()
    }

    func rename(_ role: Companion, to name: String) {
        guard !busy else { return }
        let label = RoleStore.clean(name)
        guard !label.isEmpty, name.count <= 32 else {
            issue = RoleError.name.localizedDescription
            return
        }
        if role.name == label { return }
        guard !names.contains(label) else {
            issue = "已经有同名角色，请换个名字。"
            return
        }
        do { update(try store.rename(role, to: label)) } catch { issue = error.localizedDescription }
    }

    func toggleFrame(_ role: Companion) {
        guard !busy else { return }
        do { update(try store.frame(role, circular: !role.circular)) } catch { issue = error.localizedDescription }
    }
    func replace(_ role: Companion, pose: PetPose, file: URL?) async {
        guard !busy else { return }
        progress = "正在更新\(pose.title)…"
        defer { progress = nil }
        do { update(try await store.change(role, pose: pose, asset: file)) } catch {
            issue = error.localizedDescription
        }
    }

    func remove(_ role: Companion) {
        guard !busy else { return }
        do {
            try store.remove(role)
            roles.removeAll { $0.id == role.id }
            if activeID == role.id { use(defaultRole.id) }
            if selectedID == role.id { select(activeID) }
            onChange?()
        } catch { issue = error.localizedDescription }
    }
}
