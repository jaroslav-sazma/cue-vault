import AppKit
import SwiftUI

struct VaultCommands: Commands {
    let vault: VaultController
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // The menus live as long as the app and are built at its launch, before any window, so the app
        // delegate opens the main window through their openWindow, even when SwiftUI presented none.
        let _ = AppDelegate.windowOpener(openWindow)
        CommandGroup(replacing: .appInfo) {
            Button("About Cue Vault") { openWindow(id: AboutView.id) }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Vault…") {
                guard !vault.isConfigured else { return }
                openWindow(id: VaultWindow.id)
                vault.mainSheet = .create
            }
            .keyboardShortcut("n")
            .disabled(vault.isConfigured || vault.isBusy)
            Button("Open Vault…") { Task { await VaultFileFlow.openVault(vault) } }
                .keyboardShortcut("o")
                .disabled(vault.isBusy)
            Divider()
            if vault.status.phase == .unlocked {
                Button("Lock Vault") { Task { await VaultFileFlow.lock(vault) } }
                if !vault.status.recovered {
                    Button("Show in Finder") { vault.showInFinder() }
                        .disabled(!vault.status.inFinder)
                }
            } else {
                Button("Unlock Vault") {
                    guard vault.status.phase == .locked else { return }
                    Task { await VaultFileFlow.unlock(vault) }
                }
                .disabled(vault.status.phase != .locked)
            }
        }
    }
}
