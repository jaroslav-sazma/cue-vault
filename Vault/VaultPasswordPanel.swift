import AppKit
import SwiftUI

// The window that asks for the master password whenever the vault does, made by AppKit rather than
// as a scene, so that it opens and comes to the front even while no other window of the app is open.
// It closes once the asking ends; closing it cancels the asking.
final class VaultPasswordPanel: NSObject, NSWindowDelegate {
    private let vault: VaultController
    private var window: NSWindow?
    private var shown: VaultPasswordPrompt?

    init(vault: VaultController) {
        self.vault = vault
    }

    func update() {
        guard var prompt = vault.passwordPrompt else {
            shown = nil
            guard let window else { return }
            self.window = nil
            window.close()
            return
        }
        prompt.checking = false
        // Only a new ask brings the window forward, not a status change while it is open.
        guard prompt != shown || window == nil else { return }
        shown = prompt
        let made = window == nil
        let window = window ?? make()
        self.window = window
        if let content = window.contentViewController?.view { window.setContentSize(content.fittingSize) }
        if made { window.center() }
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // Sized once per ask rather than by .preferredContentSize, which made AppKit's constraint pass and
    // the hosting view resize each other until AppKit gave up and crashed the app (macOS 27.2).
    private func make() -> NSWindow {
        let hosting = NSHostingController(rootView: VaultPasswordView(vault: vault))
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.title = String(localized: "Vault Password")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
        shown = nil
        if vault.passwordPrompt != nil { vault.cancelPasswordPrompt() }
    }
}

private struct VaultPasswordView: View {
    let vault: VaultController
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 16) {
            if let prompt = vault.passwordPrompt {
                Label("Master Password", systemImage: "lock.shield")
                    .font(.title2)
                Text(Self.explanation(prompt))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                SecureField("Master password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
                    .focused($focused)
                    .disabled(prompt.checking)
                    .onSubmit(submit)
                // One fixed line, so that the window, sized once per ask, never has to grow.
                ZStack {
                    if prompt.checking {
                        ProgressView("Checking the password…")
                            .controlSize(.small)
                    } else if prompt.retry {
                        Text("That password is wrong. Try again.")
                            .foregroundStyle(.red)
                    }
                }
                .frame(height: 20)
                HStack {
                    Button("Cancel") { vault.cancelPasswordPrompt() }
                        .keyboardShortcut(.cancelAction)
                    Button(Self.action(prompt.reason), action: submit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(password.isEmpty || prompt.checking)
                }
                .controlSize(.large)
            }
        }
        .padding(24)
        .frame(width: 380)
        .onAppear { focused = true }
        .onChange(of: vault.passwordPrompt?.checking) { _, checking in
            if checking == false { focused = true }
        }
    }

    private func submit() {
        guard !password.isEmpty, vault.passwordPrompt?.checking == false else { return }
        vault.submitPassword(password)
        password = ""
    }

    private static func explanation(_ prompt: VaultPasswordPrompt) -> String {
        let file = prompt.fileName
        return switch prompt.reason {
        case .unlock:
            String(localized: "Enter the master password of “\(file)”. Debug builds ask for it at every unlock.")
        case .keyMissing:
            String(localized: "This Mac does not have the key of “\(file)” yet. Enter its master password once; Touch ID or this Mac's password unlocks it from then on.")
        case .keyOutdated:
            String(localized: "The vault's password was changed on another device. Enter the new master password of “\(file)”.")
        case .keychainFailed:
            String(localized: "The vault's key could not be read from the keychain. Enter the master password of “\(file)”.")
        case .relocate:
            String(localized: "Enter the master password of “\(file)” to use it as your vault's file.")
        case .saveRecovered:
            String(localized: "Cue Vault was not closed properly, and the vault is still unlocked from the last session. Enter the master password of “\(file)” to save and lock it.")
        case .adopt:
            String(localized: "Enter the master password of “\(file)” to open it as your vault.")
        }
    }

    private static func action(_ reason: VaultPasswordPrompt.Reason) -> String {
        switch reason {
        case .saveRecovered: String(localized: "Lock")
        case .relocate, .adopt: String(localized: "Continue")
        case .unlock, .keyMissing, .keyOutdated, .keychainFailed: String(localized: "Unlock")
        }
    }
}
