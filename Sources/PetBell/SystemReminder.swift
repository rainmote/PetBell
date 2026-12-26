import Foundation
import PetBellCore
import UserNotifications

/// Notification Center owns the sender identity. Offer a separate image for the source of the task.
/// Each request gets a fresh copy because the system can move an attachment into its private store.
@MainActor
struct SystemReminder {
    let plain: UNNotificationRequest
    private let thumbnail: Data?
    private let directory: URL

    init(
        id: String, note: Balloon, row: Row?, thumbnail: Data?,
        directory: URL = FileManager.default.temporaryDirectory
    ) {
        let content = UNMutableNotificationContent()
        content.title = note.title
        if let project = note.project {
            content.subtitle = note.sub
            content.body = project
        } else {
            content.body = note.sub
        }
        if let row {
            content.userInfo = ["app": row.source.rawValue]
            content.threadIdentifier = row.source.rawValue
        }
        plain = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        self.directory = directory
        self.thumbnail = thumbnail
    }

    func deliver(
        ifCurrent: @MainActor () -> Bool,
        add: @MainActor (UNNotificationRequest) async throws -> Void
    ) async throws {
        guard !Task.isCancelled, ifCurrent() else { return }
        if let thumbnail, !thumbnail.isEmpty, thumbnail.count <= 256 * 1024,
            let content = plain.content.mutableCopy() as? UNMutableNotificationContent
        {
            let url = directory.appendingPathComponent("petbell-icon-" + UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: url) }
            if (try? LocalFile.write(thumbnail, to: url)) != nil,
                let image = try? UNNotificationAttachment(
                    identifier: "source", url: url,
                    options: [UNNotificationAttachmentOptionsThumbnailHiddenKey: false])
            {
                content.attachments = [image]
                let rich = UNNotificationRequest(identifier: plain.identifier, content: content, trigger: nil)
                do {
                    try await add(rich)
                    return
                } catch {
                    // An invalid attachment can reject the entire notification. Keep the original
                    // identifier and route. A denied or obsolete request must never be retried.
                    let failure = error as NSError
                    if failure.domain == UNErrorDomain && failure.code == UNError.notificationsNotAllowed.rawValue
                    {
                        throw error
                    }
                    if error is CancellationError { throw error }
                }
            }
        }
        guard !Task.isCancelled, ifCurrent() else { return }
        try await add(plain)
    }
}
