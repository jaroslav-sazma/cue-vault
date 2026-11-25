import SwiftUI

@main
struct VaultApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var vault: VaultController

    // Property initializers would run before this body, so the state is built only after the check.
    init() {
        SingleInstance.exitIfAnotherRuns()
        let router = NotificationRouter()
        let notifier = VaultNotifier()
        Diskutil.reportWaits { notifier.submit(.wait($0)) }
        let vault = VaultController(screen: ScreenObserver(), post: { notifier.submit(.notice($0)) })
        AppDelegate.vault = vault
        AppDelegate.router = router
        _vault = State(initialValue: vault)
    }

    // No window scene takes a file Finder hands over; AppDelegate does. The main window opens at every
    // start, never restored as closed: the app quits once it is closed with the vault locked.
    var body: some Scene {
        Window(Text(verbatim: "Cue Vault"), id: VaultWindow.id) {
            VaultWindow(vault: vault)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commands {
            VaultCommands(vault: vault)
        }
        Window("Vault Recovery Sheet", id: VaultRecoveryWindow.id) {
            VaultRecoveryWindow(vault: vault)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
        Window("About Cue Vault", id: AboutView.id) {
            AboutView()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
        Settings {
            VaultSettingsView(vault: vault)
        }
        .windowResizability(.contentSize)
    }
}
