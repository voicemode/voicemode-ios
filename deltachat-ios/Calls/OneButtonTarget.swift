import Foundation

/// The chat the headset's play button calls (one-button calling).
///
/// One per device, kept in UserDefaults as a CallHandle value, so it names
/// the account as well as the chat. A value that does not decode reads as
/// no target; a gone account or chat is OneButton's to refuse at use.
enum OneButtonTarget {
    static let key = "fm.oneButton.target"

    static func load(from defaults: UserDefaults = .standard) -> (accountId: Int, chatId: Int)? {
        guard let value = defaults.string(forKey: key) else { return nil }
        return CallHandle.decode(value)
    }

    static func save(accountId: Int, chatId: Int, to defaults: UserDefaults = .standard) {
        defaults.set(CallHandle.encode(accountId: accountId, chatId: chatId), forKey: key)
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }

    static func isTarget(accountId: Int, chatId: Int, in defaults: UserDefaults = .standard) -> Bool {
        guard let target = load(from: defaults) else { return false }
        return target.accountId == accountId && target.chatId == chatId
    }
}
