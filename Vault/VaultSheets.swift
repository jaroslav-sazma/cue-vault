import AppKit
import SwiftUI

enum VaultSheet: String, Identifiable {
    case create
    case changePassword

    var id: String { rawValue }
}

extension View {
    func vaultSheets(_ sheet: Binding<VaultSheet?>, vault: VaultController) -> some View {
        self.sheet(item: sheet) { which in
            switch which {
            case .create: NewVaultSheet(vault: vault)
            case .changePassword: ChangePasswordSheet(vault: vault)
            }
        }
    }
}

private struct PasswordAdvice: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("At least \(VaultPassword.minLength) characters.")
            Text("Use a long passphrase: if your cloud account is taken over, the vault file can be attacked offline, and only the password protects it.")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct NewVaultSheet: View {
    let vault: VaultController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var folder: URL?
    @State private var name = VaultFileFlow.defaultFileName
    @State private var password = ""
    @State private var confirmation = ""
    @State private var failure: String?
    @State private var folderRefusal: VaultFailure?
    @State private var creating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Vault")
                .font(.title2)
            Form {
                LabeledContent("Folder") {
                    HStack {
                        if let folder {
                            Text(folder.path(percentEncoded: false))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(folder.path(percentEncoded: false))
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Button("Choose…") {
                            let from = folder ?? FileManager.default.homeDirectoryForCurrentUser
                            guard let chosen = VaultFileFlow.chooseFolder(from: from) else { return }
                            folder = chosen
                            failure = nil
                            folderRefusal = VaultFiles.refusal(of: chosen)
                        }
                    }
                }
                TextField("File Name", text: $name)
                SecureField("Master Password", text: $password)
                SecureField("Repeat Password", text: $confirmation)
            }
            .formStyle(.columns)
            if let folderRefusal {
                Text(vault.message(for: folderRefusal))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PasswordAdvice()
            Text("Keep the master password in a password manager and on paper. Without it nobody can open the vault, not even Cue Vault.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let failure {
                Text(failure)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if creating { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Vault", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(creating || folder == nil || folderRefusal != nil || password.isEmpty || confirmation.isEmpty || name.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
        .task {
            guard folder == nil else { return }
            // Lists the Google Drive accounts, which can stall while File Provider wakes up.
            let (found, refusal) = await Task.detached {
                let found = VaultFileFlow.defaultFolder
                return (found, VaultFiles.refusal(of: found))
            }.value
            guard folder == nil else { return }
            folder = found
            folderRefusal = refusal
        }
    }

    private func create() {
        guard VaultPassword.isAcceptableNew(password) else {
            failure = vault.message(for: .weakPassword)
            return
        }
        guard password == confirmation else {
            failure = vault.message(for: .passwordsDiffer)
            return
        }
        guard let folder else { return }
        creating = true
        failure = nil
        Task {
            let result = await vault.create(in: folder, name: name, password: password)
            creating = false
            switch result {
            case .success:
                password = ""
                confirmation = ""
                dismiss()
                openWindow(id: VaultRecoveryWindow.id)
                NSApplication.shared.activate()
            case .failure(.folderNotWritable(let googleDrive)):
                folderRefusal = .folderNotWritable(googleDrive: googleDrive)
            case .failure(let error):
                failure = vault.message(for: error)
            }
        }
    }
}

private struct ChangePasswordSheet: View {
    let vault: VaultController
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var failure: String?
    @State private var changing = false
    @State private var changed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Change Master Password")
                .font(.title2)
            if changed {
                Text("The password is changed. Your other devices ask for the new one the next time they unlock the vault. Update where you keep it written down.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                Form {
                    SecureField("Current Password", text: $current)
                    SecureField("New Password", text: $new)
                    SecureField("Repeat New Password", text: $confirmation)
                }
                .formStyle(.columns)
                .disabled(changing)
                PasswordAdvice()
                Text("Older versions of the file in Google Drive's version history keep opening with the old password.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let failure {
                    Text(failure)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if changing { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Change Password", action: change)
                        .keyboardShortcut(.defaultAction)
                        .disabled(changing || current.isEmpty || new.isEmpty || confirmation.isEmpty)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func change() {
        guard VaultPassword.isAcceptableNew(new) else {
            failure = vault.message(for: .weakPassword)
            return
        }
        guard new == confirmation else {
            failure = vault.message(for: .passwordsDiffer)
            return
        }
        changing = true
        failure = nil
        Task {
            let result = await vault.changePassword(current: current, new: new)
            changing = false
            switch result {
            case .success:
                current = ""
                new = ""
                confirmation = ""
                changed = true
            case .failure(let error):
                failure = vault.message(for: error)
            }
        }
    }
}
