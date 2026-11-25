import AppKit
import SwiftUI

struct VaultSettingsView: View {
    let vault: VaultController
    @Environment(\.openWindow) private var openWindow
    @State private var sheet: VaultSheet?
    @State private var confirmingForget = false

    var body: some View {
        let status = vault.status
        let busy = vault.isBusy
        Form {
            Section {
                Toggle(isOn: Binding(get: { vault.openInFinder }, set: { vault.setOpenInFinder($0) })) {
                    Text("Open in Finder After Unlocking")
                    Text("Opens a Finder window on your home folder as soon as the vault is unlocked, with the link to the Vault disk selected. Show in Finder does so any time.")
                }
                Toggle(isOn: Binding(get: { vault.forceAutoLock }, set: { vault.setForceAutoLock($0) })) {
                    Text("Lock Even When Files Are Open")
                    Text("When the screen locks, the Mac sleeps or you switch to another user, the vault locks even while apps hold its files open. Changes not saved in those apps are lost.")
                }
            }
            if status.isConfigured {
                Section("Vault File") {
                    LabeledContent {
                        Button("Change Location…") {
                            Task { await VaultFileFlow.changeLocation(vault, title: String(localized: "Choose the vault file to use from now on.")) }
                        }
                        .disabled(busy || status.hasSession)
                        .help(status.hasSession ? String(localized: "Lock the vault first.") : "")
                    } label: {
                        Text(status.fileName ?? "")
                        if let path = status.filePath {
                            Text(URL(filePath: path).deletingLastPathComponent().path(percentEncoded: false))
                                .textSelection(.enabled)
                        }
                    }
                }
                Section("Master Password") {
                    LabeledContent {
                        Button("Change Password…") { sheet = .changePassword }
                            .disabled(busy)
                    } label: {
                        Text("Password")
                        Text("Gives the vault a new key; your other devices ask for the new password.")
                    }
                    LabeledContent {
                        Button("Recovery Sheet…") {
                            openWindow(id: VaultRecoveryWindow.id)
                            NSApplication.shared.activate()
                        }
                    } label: {
                        Text("Recovery sheet")
                        Text("Where the vault is and how to open it without the apps, ready to print.")
                    }
                }
                Section {
                    let lockFirst = status.hasSession
                    LabeledContent {
                        Button("Forget This Vault…", role: .destructive) { confirmingForget = true }
                            .disabled(busy || lockFirst)
                            .help(lockFirst ? String(localized: "Lock the vault first.") : "")
                    } label: {
                        Text("Forget")
                        Text("Stops using this vault on this Mac and removes its key. The file stays.")
                    }
                }
            } else {
                Section {
                    Text("No vault is set up. Create one or open an existing one in the Cue Vault window.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .vaultSheets($sheet, vault: vault)
        .confirmationDialog("Forget this vault?", isPresented: $confirmingForget) {
            Button("Forget Vault", role: .destructive) {
                Task {
                    if case .failure(let failure) = await vault.forget() {
                        await VaultFileFlow.report(failure, vault: vault)
                    }
                }
            }
        } message: {
            Text("Cue Vault stops using “\(status.fileName ?? "")” and removes its key from this Mac. The file itself is kept where it is; open it again with Open Existing Vault… in the Cue Vault window.")
        }
    }
}
