import Foundation
import PetBellCore

// Permission hooks are observers. Even on failure return no authorization decision.
func observe() {
    guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--permission",
        let source = Source(rawValue: CommandLine.arguments[2])
    else { return }
    let handle = FileHandle.standardInput
    var body = Data()
    while let bytes = try? handle.read(upToCount: 65536), !bytes.isEmpty {
        guard body.count + bytes.count <= 2_097_152 else { return }
        body.append(bytes)
    }
    guard body.count <= 2_097_152, let raw = json(body),
        let event = BridgeEvent.permission(source, raw: raw, environment: ProcessInfo.processInfo.environment)
    else { return }
    try? event.enqueue(home: Home())
}
observe()
print("{}")
