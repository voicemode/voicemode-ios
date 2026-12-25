import Foundation

/// The mark by which a contact says it is an agent: its status starts with
/// "Agent on VoiceMode".
///
/// Anybody can type these words, so only a view may hang on the answer; never
/// a call answered, a chat accepted, a key or an approval.
enum AgentMark {
    static let words = "Agent on VoiceMode"

    /// Whether `status` starts with the words, in any case, after any leading
    /// white space. The words must end there: a letter or a digit right after
    /// them makes another word.
    static func saysAgent(status: String) -> Bool {
        let text = status.drop(while: { $0.isWhitespace })
        guard text.prefix(words.count).lowercased() == words.lowercased() else { return false }
        guard let next = text.dropFirst(words.count).first else { return true }
        return !next.isLetter && !next.isNumber
    }

    /// Whether to show a contact as an agent: it is a bot, or its status says so.
    /// Only a view may hang on this answer, as anybody can type the words.
    static func isAgent(isBot: Bool, status: String) -> Bool {
        isBot || saysAgent(status: status)
    }
}
