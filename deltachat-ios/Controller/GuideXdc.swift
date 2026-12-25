import Foundation
import DcCore

/// The guide the app carries: Assets/guide.xdc.
///
/// A chat's guide is the newest webxdc message in it whose file is, byte for
/// byte, the bundled one. So a person's other device finds the one this device
/// sent, and a new bundle in an app update is sent once more.
enum GuideXdc {
    /// One webxdc message of a chat: its id, its file's size, and its bytes when asked.
    struct Candidate {
        let id: Int
        let size: Int
        let bytes: () -> Data?
    }

    /// The bundled guide's bytes, read once; nil when the app carries none.
    static let bundled: Data? = Bundle.main
        .url(forResource: "guide", withExtension: "xdc", subdirectory: "Assets")
        .flatMap { try? Data(contentsOf: $0) }

    /// The id of the guide among `candidates`, which come oldest first as the
    /// core lists a chat's media, or nil. A candidate's bytes are read only
    /// when its size is the bundle's.
    static func pick(_ candidates: [Candidate], bundled: Data) -> Int? {
        candidates.last(where: { $0.size == bundled.count && $0.bytes() == bundled })?.id
    }

    /// The last answer for one chat, good while the chat's app messages are the
    /// same ones. The chat's header asks on every message, delivery and read
    /// receipt, and a look loads each app message and reads a file.
    struct Memo {
        private var ids: [Int]?
        private var found: Int?

        /// The last answer when `now` is the list it was given for, else `look`'s.
        mutating func answer(for now: [Int], look: ([Int]) -> Int?) -> Int? {
            if ids != now {
                found = look(now)
                ids = now
            }
            return found
        }
    }

    /// The ids of the chat's app messages, oldest first: one query, no message loaded.
    static func appIds(in dcContext: DcContext, chatId: Int) -> [Int] {
        dcContext.getChatMedia(chatId: chatId, messageType: DC_MSG_WEBXDC, messageType2: 0, messageType3: 0)
    }

    /// The guide among these app messages, or nil when none of them is it.
    static func find(in dcContext: DcContext, ids: [Int]) -> Int? {
        guard let bundled else { return nil }
        return pick(ids.map { id in
            let msg = dcContext.getMessage(id: id)
            return Candidate(id: id, size: msg.filesize, bytes: { msg.fileURL.flatMap { try? Data(contentsOf: $0) } })
        }, bundled: bundled)
    }

    /// The chat's guide, or nil when it has none.
    static func find(in dcContext: DcContext, chatId: Int) -> Int? {
        find(in: dcContext, ids: appIds(in: dcContext, chatId: chatId))
    }

    /// The chat's guide, sent into the chat first when it has none. nil when
    /// the app carries no bundle or the core refused the send.
    static func findOrSend(in dcContext: DcContext, chatId: Int) -> Int? {
        if let id = find(in: dcContext, chatId: chatId) { return id }
        guard let url = Bundle.main.url(forResource: "guide", withExtension: "xdc", subdirectory: "Assets") else { return nil }
        let msg = dcContext.newMessage(viewType: DC_MSG_WEBXDC)
        msg.setFile(filepath: url.path, fileName: "guide.xdc")
        dcContext.sendMessage(chatId: chatId, message: msg)
        return find(in: dcContext, chatId: chatId)
    }
}
