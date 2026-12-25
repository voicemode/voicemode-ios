import Foundation

/// The value of a call's `CXHandle`: it names the account and the chat, so a
/// call from the Recents list (and later from Siri) can be placed again.
///
/// The form is `dc:ACCOUNT:CHAT`, both ids in decimal. The chat's name goes in
/// `CXCallUpdate.localizedCallerName`, so Recents still shows the name.
enum CallHandle {
    static let scheme = "dc"

    static func encode(accountId: Int, chatId: Int) -> String {
        return "\(scheme):\(accountId):\(chatId)"
    }

    /// The account and chat a handle names, or nil for any other value,
    /// such as the chat names that older builds put in the handle. Core's ids
    /// are UInt32, so a larger number is refused here rather than trapping in
    /// `getChat`.
    static func decode(_ value: String) -> (accountId: Int, chatId: Int)? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == scheme,
              let accountId = positiveInt(parts[1]),
              let chatId = positiveInt(parts[2]) else {
            return nil
        }
        return (accountId, chatId)
    }

    private static func positiveInt(_ part: Substring) -> Int? {
        guard !part.isEmpty, part.allSatisfy({ ("0"..."9").contains($0) }),
              let number = Int(part), number > 0, number <= Int(UInt32.max) else {
            return nil
        }
        return number
    }
}

/// Which 1:1 chat a spoken name means, when Siri is asked to call someone.
/// A pure function over names and chat ids, so it can be tested without Siri.
enum CallContactMatch: Equatable {
    case one(chatId: Int)
    case several(chatIds: [Int])
    case none

    /// Matches `spoken` against each chat's name, ignoring case and
    /// surrounding whitespace. Only a whole name matches.
    static func match(spoken: String, in chats: [(name: String, chatId: Int)]) -> CallContactMatch {
        let wanted = normalized(spoken)
        guard !wanted.isEmpty else { return .none }
        let chatIds = chats.filter { normalized($0.name) == wanted }.map(\.chatId)
        switch chatIds.count {
        case 0: return .none
        case 1: return .one(chatId: chatIds[0])
        default: return .several(chatIds: chatIds)
        }
    }

    private static func normalized(_ name: String) -> String {
        return name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
