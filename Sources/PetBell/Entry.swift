import AppKit
import PetBellCore
import SwiftUI
import UserNotifications

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var desktop: Desktop?
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
            if let directory = ProcessInfo.processInfo.environment["PETBELL_QA_DIR"] {
                Task {
                    if ProcessInfo.processInfo.environment["PETBELL_QA_ICONS"] == "1" {
                        await QA.icons(URL(fileURLWithPath: directory))
                    } else if ProcessInfo.processInfo.environment["PETBELL_QA_GLANCE"] == "1" {
                        await QA.glance(URL(fileURLWithPath: directory))
                    } else if let path = ProcessInfo.processInfo.environment["PETBELL_QA_ROLE"] {
                        await QA.roles(URL(fileURLWithPath: directory), example: URL(fileURLWithPath: path))
                    } else {
                        await QA.run(URL(fileURLWithPath: directory))
                    }
                    NSApp.terminate(nil)
                }
                return
            }
        #endif
        if let bundle = Bundle.main.bundleIdentifier {
            if let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first(where: {
                $0.processIdentifier != getpid()
            }) {
                other.activate(options: [])
                NSApp.terminate(nil)
                return
            }
            UNUserNotificationCenter.current().delegate = self
        }
        let model = PetModel()
        let desktop = Desktop(model)
        self.desktop = desktop
        desktop.launch()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let desk = desktop {
            desk.model.petVisible = true
            desk.show(atPet: true)
        }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { desktop?.shutdown() }
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let app = response.notification.request.content.userInfo["app"] as? String
        let id = response.notification.request.identifier
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
            let app, let source = Source(rawValue: app)
        else { return }
        await MainActor.run { self.desktop?.model.openedNotification(id, source: source) }
    }
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}
@main
enum Entry {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
