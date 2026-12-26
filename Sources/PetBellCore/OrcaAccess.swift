import Foundation

/// Uses only the local host and the extension's own key. Never accept an approval
/// fingerprint, capability or executable command from a status response.
public struct OrcaAccess: Sendable, Equatable {
    public enum Plugin: String, Sendable {
        case missing = "未安装", ready = "已配置", review = "等待审核", stopped = "未运行", unknown = "尚未检测"
    }
    public let plugin: Plugin
    public let statusHooks: Bool?
    public init(plugin: Plugin = .unknown, statusHooks: Bool? = nil) {
        self.plugin = plugin
        self.statusHooks = statusHooks
    }
    public static func decode(list: Data?, hooks: Data?) -> Self {
        func contents(_ data: Data?) -> Object? {
            guard let data, let output = json(data), output["ok"] as? Bool == true else { return nil }
            return output["result"] as? Object
        }
        let hooksOn = contents(hooks)?["enabled"] as? Bool
        guard let plugins = contents(list)?["plugins"] as? [Object] else {
            return Self(statusHooks: hooksOn)
        }
        guard let own = plugins.first(where: { $0["pluginKey"] as? String == "local.petbell" }) else {
            return Self(plugin: .missing, statusHooks: hooksOn)
        }
        if own["needsReconsent"] as? Bool == true { return Self(plugin: .review, statusHooks: hooksOn) }
        let status = own["status"] as? String ?? ""
        let phase: Plugin = ["running", "idle", "enabled"].contains(status) ? .ready : .stopped
        return Self(plugin: phase, statusHooks: hooksOn)
    }

    public static func check(cli: URL) async -> Self {
        async let list = Command.read(cli, ["plugin", "list", "--environment", "local", "--json"], timeout: 3)
        async let hooks = Command.read(
            cli, ["agent", "hooks", "status", "--environment", "local", "--json"], timeout: 3)
        return await decode(list: list, hooks: hooks)
    }

    public static func reviewCommand(folder: URL) -> String? {
        guard folder.isFileURL,
            !folder.path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { return nil }
        let path = folder.path.replacingOccurrences(of: "'", with: "'\\''")
        return "orca plugin install '" + path + "' --environment local"
    }
}
