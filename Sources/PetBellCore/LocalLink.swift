import Foundation

/// Only create a local navigation route, never a compose URL or a URL supplied by a log.
public enum LocalLink {
    public static func thread(_ key: Key, t3Environment: String? = nil) -> URL? {
        switch key.source {
        case .codex:
            guard let id = UUID(uuidString: key.session) else { return nil }
            return URL(string: "codex://threads/" + id.uuidString.lowercased())
        case .t3:
            guard let raw = t3Environment?.trimmingCharacters(in: .whitespacesAndNewlines),
                let environment = UUID(uuidString: raw),
                !key.session.isEmpty, key.session.utf8.count <= 240,
                key.session.unicodeScalars.allSatisfy({
                    CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_:")
                        .contains($0)
                })
            else { return nil }
            let id = key.session.replacingOccurrences(of: ":", with: "%3A")
            return URL(string: "t3code://threads/" + environment.uuidString.lowercased() + "/" + id)
        case .orca, .claude, .openDesign: return nil
        }
    }
}
