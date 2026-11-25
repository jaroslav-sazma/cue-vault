import Foundation
import UserNotifications
import os

// The app's own notifications: the vault's notices and the one that says a disk tool does not answer.
// Commands run strictly one after another in submission order, so a hide never overtakes the show
// before it. A notice never names a file from inside the vault; the window shows that.
actor VaultNotifier {
    nonisolated enum Command: Sendable {
        case notice(VaultNotice)
        case wait(VaultToolWaits.Change)
    }

    private let center: UNUserNotificationCenter
    private let log = Logger(subsystem: "app.cue.vault", category: "notifications")
    nonisolated private let commands: AsyncStream<Command>.Continuation

    init() {
        let center = UNUserNotificationCenter.current()
        self.center = center
        let (stream, continuation) = AsyncStream.makeStream(of: Command.self)
        commands = continuation
        Task {
            for await command in stream {
                await self.run(command)
            }
        }
        // A wait notice left by an earlier run has no tool behind it.
        center.removeDeliveredNotifications(withIdentifiers: [VaultToolWaits.identifier])
    }

    // At the quit, outside the command stream: a queued hide may not run before the process exits.
    nonisolated static func removeWaitNotice() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [VaultToolWaits.identifier])
        center.removeDeliveredNotifications(withIdentifiers: [VaultToolWaits.identifier])
    }

    nonisolated func submit(_ command: Command) {
        commands.yield(command)
    }

    nonisolated static func categoryDefinitions() -> Set<UNNotificationCategory> {
        let stopWaiting = UNNotificationAction(identifier: VaultToolWaits.stopAction, title: String(localized: "Stop Waiting"), options: [])
        return [
            UNNotificationCategory(identifier: VaultNotice.category, actions: [], intentIdentifiers: [], options: []),
            UNNotificationCategory(
                identifier: VaultToolWaits.category, actions: [stopWaiting], intentIdentifiers: [], options: []
            ),
        ]
    }

    private func run(_ command: Command) async {
        switch command {
        case .notice(let vaultNotice):
            await notice(vaultNotice.text, identifier: vaultNotice.identifier, category: VaultNotice.category, sound: true)
        case .wait(.show(let text, let sound)):
            await notice(text, identifier: VaultToolWaits.identifier, category: VaultToolWaits.category, sound: sound)
        case .wait(.hide):
            center.removePendingNotificationRequests(withIdentifiers: [VaultToolWaits.identifier])
            center.removeDeliveredNotifications(withIdentifiers: [VaultToolWaits.identifier])
        case .wait(.none):
            break
        }
    }

    private func notice(_ text: LocalNoticeText, identifier: String, category: String, sound: Bool) async {
        guard await authorized() else { return }
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.subtitle = text.subtitle
        content.body = text.body
        content.categoryIdentifier = category
        content.interruptionLevel = .active
        content.sound = sound ? .default : nil
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        } catch {
            log.error("\(category, privacy: .public) notice failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // Asked for the first time a notice is due, never at launch.
    private func authorized() async -> Bool {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional:
            return true
        case .denied:
            log.info("notifications are not allowed for Cue Vault; the window shows the last notice")
            return false
        default:
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound])
                log.info("notification authorization requested, granted=\(granted)")
                return granted
            } catch {
                let status = await center.notificationSettings().authorizationStatus
                log.info(
                    "notification authorization request failed: \(error.localizedDescription, privacy: .public); status now \(status.rawValue)"
                )
                return status == .authorized || status == .provisional
            }
        }
    }
}

// The app's one UNUserNotificationCenterDelegate. Set at launch, not on first use: a response to a
// notification left over from an earlier run only reaches the delegate if it is already in place.
// setNotificationCategories replaces the whole set, so every category is registered here.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(VaultNotifier.categoryDefinitions())
    }

    // Called only while the app is active.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    // A click on a notice brings the main window, which shows it; the wait's Stop Waiting ends the
    // tool. Every other response is dropped.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        if request.content.categoryIdentifier == VaultToolWaits.category, response.actionIdentifier == VaultToolWaits.stopAction {
            Diskutil.stopWaiting()
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            await MainActor.run { AppDelegate.showMainWindow() }
        }
    }
}
