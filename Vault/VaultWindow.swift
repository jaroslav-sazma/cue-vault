import AppKit
import SwiftUI

struct VaultWindow: View {
    static let id = "vault"

    @Bindable var vault: VaultController

    var body: some View {
        Group {
            if !vault.statusKnown {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else if vault.status.isConfigured {
                VaultOverview(vault: vault)
            } else {
                VaultWelcome(vault: vault)
            }
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .vaultSheets($vault.mainSheet, vault: vault)
        .onAppear { vault.mainWindowShown() }
        .onDisappear { vault.mainWindowClosed() }
        .onChange(of: vault.lastNoticeAt) { vault.mainWindowShown() }
    }
}

private struct VaultWelcome: View {
    let vault: VaultController

    var body: some View {
        ContentUnavailableView {
            Label("No Vault Yet", systemImage: "lock.shield")
        } description: {
            Text("A vault keeps certificates and other sensitive files in one encrypted file, best in your Google Drive. Unlocked with Touch ID or this Mac's password, it opens in Finder as a disk: an encrypted disk image on this Mac, so nothing of it is ever stored unencrypted.")
        } actions: {
            HStack(spacing: 12) {
                Button("Open Existing Vault…") { Task { await VaultFileFlow.openVault(vault) } }
                    .buttonStyle(.glass)
                Button("New Vault…") { vault.mainSheet = .create }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(.vertical, 32)
    }
}

private struct VaultOverview: View {
    let vault: VaultController

    var body: some View {
        let status = vault.status
        Form {
            Section {
                VaultStateRow(vault: vault)
            }
            if status.recovered {
                Section {
                    RecoveredRow(vault: vault)
                }
            }
            if status.diskUnavailable {
                Section {
                    UnavailableRow(vault: vault)
                }
            }
            if let notice = vault.lastNotice {
                Section {
                    NoticeRow(notice: notice, at: vault.lastNoticeAt) { vault.dismissNotice() }
                }
            }
            Section {
                if let path = status.filePath {
                    LabeledContent("Folder") {
                        Text(URL(filePath: path).deletingLastPathComponent().path(percentEncoded: false))
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                }
                if status.fileMissing {
                    LabeledContent {
                        HStack {
                            if !status.hasSession {
                                Button("Remove from Cue Vault…") { Task { await VaultFileFlow.remove(vault) } }
                            }
                            Button("Locate Vault…") {
                                Task { await VaultFileFlow.changeLocation(vault, title: String(localized: "Find your vault file.")) }
                            }
                        }
                        .disabled(vault.isBusy)
                    } label: {
                        Text("Not found")
                            .foregroundStyle(.red)
                        if status.misplaced {
                            Text(vault.message(for: .fileMisplaced))
                        } else if let place = status.placeAway {
                            Text(PlaceAwayText.short(place))
                        }
                    }
                }
                LabeledContent(
                    "Last Written",
                    value: status.writtenAt?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Shown once unlocked")
                )
            } footer: {
                Text("Unlocked, the vault is a disk named Vault in Finder: an encrypted disk image whose key lives only in Cue Vault's memory, in a folder no other account on this Mac can open. Locking it, ejecting it in Finder, locking the screen, switching to another user or sleep writes its changes back to the file. Save and close the documents you opened from it before you lock it or leave the Mac. In Google Drive, make the vault file available offline.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
    }
}

private struct VaultStateRow: View {
    let vault: VaultController

    var body: some View {
        let status = vault.status
        let busy = vault.isBusy
        HStack(spacing: 14) {
            Image(systemName: symbol(status))
                .font(.largeTitle)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(status.phase == .unlocked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .symbolEffect(.pulse, isActive: busy)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.fileName ?? "")
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(status.label)
                    .foregroundStyle(status.fileMissing && status.phase == .locked ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 12)
            if busy {
                ProgressView()
                    .controlSize(.small)
            }
            if status.phase == .unlocked, !status.recovered {
                Button("Show in Finder") { vault.showInFinder() }
                    .buttonStyle(.glass)
                    .disabled(!status.inFinder)
            }
            primary(status, busy: busy)
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
        .padding(.vertical, 6)
    }

    @ViewBuilder private func primary(_ status: VaultStatus, busy: Bool) -> some View {
        if status.phase == .unlocked || status.phase == .locking {
            Button("Lock") { Task { await VaultFileFlow.lock(vault) } }
                .disabled(busy)
        } else {
            Button("Unlock") { Task { await VaultFileFlow.unlock(vault) } }
                .disabled(busy)
        }
    }

    private func symbol(_ status: VaultStatus) -> String {
        if status.fileMissing && status.phase == .locked { return "exclamationmark.lock.fill" }
        return switch status.phase {
        case .unlocked, .locking: "lock.open.fill"
        default: "lock.fill"
        }
    }
}

private struct RecoveredRow: View {
    let vault: VaultController

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            let saved = vault.status.recoveredSaved
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(saved ? RecoveredText.savedTitle : RecoveredText.title)
                        .bold()
                    Text(saved ? RecoveredText.saved : RecoveredText.unsaved)
                    if !saved {
                        Text(RecoveredText.hidden)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if saved {
                        Button("Lock") { Task { await VaultFileFlow.lock(vault) } }
                    } else {
                        Button("Save and Lock") { Task { await VaultFileFlow.lock(vault) } }
                        Button("Discard Changes…") { Task { await VaultFileFlow.discardRecovered(vault) } }
                    }
                }
                .disabled(vault.isBusy)
            }
            Spacer()
        }
    }
}

private struct UnavailableRow: View {
    let vault: VaultController

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(UnavailableText.title)
                        .bold()
                    Text(UnavailableText.body)
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if vault.status.mountFolderNotEmpty {
                        Button("Show Folder") { Task { await vault.showMountFolder() } }
                    }
                    Button("Close Without Saving…") { Task { await VaultFileFlow.closeWithoutSaving(vault) } }
                }
                .disabled(vault.isBusy)
            }
            Spacer()
        }
    }
}

// The last notice stays here, with what a notification may not name, for a user who has
// notifications off or missed one.
private struct NoticeRow: View {
    let notice: VaultNotice
    let at: Date?
    let dismiss: () -> Void

    var body: some View {
        let text = notice.text
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.bubble.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(text.title)
                    .bold()
                ForEach([text.subtitle, text.body, notice.detail ?? ""].filter { !$0.isEmpty }, id: \.self) {
                    Text($0)
                }
                if let at {
                    Text(at.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            Spacer()
            Button("Dismiss", action: dismiss)
        }
    }
}
