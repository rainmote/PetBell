import Foundation
import XCTest

@testable import PetBellCore

final class AccessTests: XCTestCase {
    func testOrcaAccessDetectionConfinedToOwnPlugin() throws {
        let hooks = Data(#"{"ok":true,"result":{"enabled":false}}"#.utf8)
        func read(_ key: String, _ review: Bool) throws -> OrcaAccess {
            let plugin: Object = ["pluginKey": key, "status": "idle", "needsReconsent": review]
            let list = try JSONSerialization.data(
                withJSONObject: ["ok": true, "result": ["plugins": [plugin]]] as Object)
            return OrcaAccess.decode(list: list, hooks: hooks)
        }
        XCTAssertEqual(try read("another.petbell", false).plugin, .missing)
        XCTAssertEqual(try read("local.petbell", true).plugin, .review)
        XCTAssertEqual(try read("local.petbell", false).plugin, .ready)
        XCTAssertEqual(try read("local.petbell", false).statusHooks, false)
        XCTAssertEqual(OrcaAccess.decode(list: nil, hooks: nil).plugin, .unknown)
    }
    func testPluginCommandIsReviewOnlyAndHandlesSingleQuotes() throws {
        let folder = URL(fileURLWithPath: "/tmp/one's folder/Orca")
        let text = try XCTUnwrap(OrcaAccess.reviewCommand(folder: folder))
        XCTAssertEqual(text, "orca plugin install '/tmp/one'\\''s folder/Orca' --environment local")
        XCTAssertFalse(text.contains("--approve"))
        XCTAssertNil(OrcaAccess.reviewCommand(folder: URL(fileURLWithPath: "/tmp/unsupported\nname")))
    }
}
