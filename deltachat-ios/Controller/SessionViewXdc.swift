import Foundation
import DcCore

/// The Session View an agent sends into its chat: a webxdc app known by the name in its manifest.
/// An agent names each one for its session: "Session view:", then its own name and the time;
/// the app built by hand is "Session View" alone.
enum SessionViewXdc {
    static let name = "Session View"

    /// Whether an app's name is a Session View's: ours, in any case, alone or with a colon and a title after it.
    static func isOurs(_ appName: String) -> Bool {
        guard appName.prefix(name.count).caseInsensitiveCompare(name) == .orderedSame else { return false }
        let rest = appName.dropFirst(name.count)
        return rest.isEmpty || rest.hasPrefix(":")
    }

    /// The newest of the chat's app messages with that name, or nil. `ids` come
    /// oldest first, as the core lists a chat's media; names are read from the newest back.
    static func pick(_ ids: [Int], name: (Int) -> String?) -> Int? {
        ids.last(where: { name($0).map(isOurs) ?? false })
    }

    /// The newest Session View among these app messages, which come oldest first, or nil.
    static func find(in dcContext: DcContext, ids: [Int]) -> Int? {
        pick(ids, name: { dcContext.getMessage(id: $0).getWebxdcInfo()?.name })
    }

    static func find(in dcContext: DcContext, chatId: Int) -> Int? {
        find(in: dcContext, ids: GuideXdc.appIds(in: dcContext, chatId: chatId))
    }
}
