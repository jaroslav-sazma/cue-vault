import AppKit
import CoreGraphics
import os

enum ScreenEvent {
    case systemWillSleep
    case locked
    case unlocked
}

// The sleep and screen lock observers the vault listens to while it is being unlocked or its disk is
// mounted: registered with the first listener and removed with the last. Callbacks only; nothing is
// scheduled here.
final class ScreenObserver {
    private let log = Logger(subsystem: "app.cue.vault", category: "screen")
    private var listeners: [Int: (ScreenEvent) -> Void] = [:]
    private var nextListener = 0
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var lockedNow = false

    // Read from the session while nobody listens, so a lock that came before the first listener counts.
    var unlocked: Bool {
        observers.isEmpty ? !(Self.isLocked() ?? false) : !lockedNow
    }

    // Nil when the session dictionary cannot be read; a missing key means unlocked.
    private static func isLocked() -> Bool? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    @discardableResult
    func listen(_ listener: @escaping (ScreenEvent) -> Void) -> Int {
        if observers.isEmpty { start() }
        nextListener += 1
        listeners[nextListener] = listener
        return nextListener
    }

    func stopListening(_ token: Int) {
        listeners[token] = nil
        guard listeners.isEmpty else { return }
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
    }

    private func start() {
        lockedNow = Self.isLocked() ?? false
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification, .systemWillSleep)
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked"), .locked)
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked"), .unlocked)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ event: ScreenEvent) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed(event) }
        }
        observers.append((center, token))
    }

    private func changed(_ event: ScreenEvent) {
        let name: String
        switch event {
        case .systemWillSleep:
            name = "Mac going to sleep"
        case .locked:
            lockedNow = true
            name = "screen locked"
        case .unlocked:
            lockedNow = false
            name = "screen unlocked"
        }
        log.info("\(name, privacy: .public)")
        for (_, listener) in listeners.sorted(by: { $0.key < $1.key }) {
            listener(event)
        }
    }
}
