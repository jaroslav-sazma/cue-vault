import AppKit
import SwiftUI

// Never holds the password: the sheet is printed and may lie in a drawer.
struct VaultRecoveryWindow: View {
    static let id = "vault-recovery"

    let vault: VaultController
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let items = RecoverySheet.items(vault.status)
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(RecoverySheet.title)
                        .font(.title2.bold())
                    if items.isEmpty {
                        Text("No vault is set up.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.heading)
                                .font(.headline)
                            Text(item.body)
                                .font(item.monospaced ? .body.monospaced() : .body)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Print…") { RecoverySheet.print(items) }
                    .disabled(items.isEmpty)
                Button("Done") { dismissWindow(id: Self.id) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 520, height: 560)
    }
}

private enum RecoverySheet {
    struct Item: Identifiable {
        var heading: String
        var body: String
        var monospaced = false

        var id: String { heading }
    }

    static let title = String(localized: "Cue Vault — Recovery Sheet")

    static func items(_ status: VaultStatus) -> [Item] {
        guard let path = status.filePath, let name = status.fileName else { return [] }
        let folder = URL(filePath: path).deletingLastPathComponent().path(percentEncoded: false)
        return [
            Item(heading: String(localized: "Vault file"), body: name),
            Item(heading: String(localized: "Kept in"), body: folder),
            Item(heading: String(localized: "Vault ID"), body: grouped(status.vaultID ?? String(localized: "unknown")), monospaced: true),
            Item(
                heading: String(localized: "To recover without the apps"),
                body: String(localized: """
                1. Download the vault file from drive.google.com — from the trash or the version history if need be — or take a copy you keep elsewhere.
                2. Download the script from https://github.com/jaroslav-sazma/cue-launcher/blob/main/scripts/cuevault.py, and cuevault-requirements.txt from the same folder.
                3. Follow "Recovering the vault without the apps" at https://github.com/jaroslav-sazma/cue-vault#recovering-the-vault-without-the-apps: install Python 3.9 or newer and the pinned dependency, run cuevault.py extract with the vault file and your master password, and unpack the tar file it writes.
                """)
            ),
            Item(
                heading: String(localized: "Master password"),
                body: String(localized: "Write down where your master password is kept — never the password itself on this sheet. Without it the vault cannot be opened by anyone.\n\nKept at: ______________________________________")
            ),
            Item(heading: String(localized: "Printed"), body: Date.now.formatted(date: .long, time: .shortened)),
        ]
    }

    private static func grouped(_ hex: String) -> String {
        stride(from: 0, to: hex.count, by: 8).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return String(hex[start ..< (hex.index(start, offsetBy: 8, limitedBy: hex.endIndex) ?? hex.endIndex)])
        }
        .joined(separator: " ")
    }

    // Printed through a text view, which paginates; always black on white, whatever the appearance.
    static func print(_ items: [Item]) {
        let text = NSMutableAttributedString()
        let ink = NSColor.black
        text.append(NSAttributedString(
            string: "\(title)\n\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: ink]
        ))
        for item in items {
            text.append(NSAttributedString(
                string: "\(item.heading)\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: ink]
            ))
            let font = item.monospaced ? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular) : NSFont.systemFont(ofSize: 11)
            text.append(NSAttributedString(string: "\(item.body)\n\n", attributes: [.font: font, .foregroundColor: ink]))
        }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 1))
        view.appearance = NSAppearance(named: .aqua)
        view.backgroundColor = .white
        view.isVerticallyResizable = true
        view.textStorage?.setAttributedString(text)
        view.sizeToFit()
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = String(localized: "Cue Vault Recovery Sheet")
        operation.run()
    }
}
