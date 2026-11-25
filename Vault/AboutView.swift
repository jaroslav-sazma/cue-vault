import AppKit
import SwiftUI

struct AboutView: View {
    static let id = "about"

    private static let source = URL(string: "https://github.com/jaroslav-sazma/cue-vault")!
    private static let notice = URL(string: "https://github.com/jaroslav-sazma/cue-vault/blob/main/NOTICE")!

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text(verbatim: Bundle.main.displayName ?? "Cue Vault")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Version \(Bundle.main.versionLabel)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 10) {
                Text("Keeps certificates and other sensitive files in one encrypted vault file, best in your Google Drive, and opens it on this Mac as an encrypted disk image, so nothing of it is ever stored unencrypted. It collects nothing and connects to nothing; Google Drive's own app syncs the file.")
                Text("Copyright © 2026 Jaroslav Sazma. Free software under GPL-3.0-or-later, with the additional terms in the license notice.")
                    .foregroundStyle(.secondary)
                Text("Not affiliated with, endorsed by, or sponsored by Google. Google Drive is a trademark of Google LLC.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                Link("Source Code", destination: Self.source)
                Link("License Notice", destination: Self.notice)
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(width: 400)
    }
}

extension Bundle {
    var displayName: String? {
        object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? object(forInfoDictionaryKey: "CFBundleName") as? String
    }

    var versionLabel: String {
        let version = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }
}
