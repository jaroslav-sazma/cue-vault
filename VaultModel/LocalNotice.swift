import Foundation

nonisolated struct LocalNoticeText: Equatable, Sendable {
    var title: String
    var subtitle: String
    var body: String
}

// One delivered notification per notice kind: a repeat replaces the one before.
nonisolated extension VaultNotice {
    static let category = "cue-vault"

    var identifier: String { "notice.\(kind)" }
}
