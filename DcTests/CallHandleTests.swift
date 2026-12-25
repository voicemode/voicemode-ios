import Testing
@testable import deltachat_ios

struct CallHandleTests {
    @Test func encodesAccountAndChat() {
        #expect(CallHandle.encode(accountId: 1, chatId: 12) == "dc:1:12")
    }

    @Test(arguments: [(1, 10), (2, 12), (7, 4_294_967_295)])
    func roundTrips(accountId: Int, chatId: Int) throws {
        let decoded = try #require(CallHandle.decode(CallHandle.encode(accountId: accountId, chatId: chatId)))
        #expect(decoded.accountId == accountId)
        #expect(decoded.chatId == chatId)
    }

    @Test func decodesAccountBeforeChat() throws {
        let decoded = try #require(CallHandle.decode("dc:3:42"))
        #expect(decoded.accountId == 3)
        #expect(decoded.chatId == 42)
    }

    @Test(arguments: [
        "",            // empty
        "Nora",        // a chat name, as older builds put in the handle
        "dc",          // prefix only
        "dc:1",        // missing chat
        "dc:1:",       // empty chat
        "dc::12",      // empty account
        "dc:1:12:5",   // one part too many
        "xc:1:12",     // wrong prefix
        "DC:1:12",     // the prefix is lowercase
        "dc:a:12",     // account not a number
        "dc:1:b",      // chat not a number
        "dc:+1:12",    // a sign is not a digit
        "dc:-1:12",    // negative
        "dc:1:0",      // zero
        "dc: 1:12",    // whitespace
        "dc:1:4294967296", // past UInt32, which getChat would trap on
        "dc:99999999999999999999:1", // past Int
    ])
    func rejects(_ value: String) {
        #expect(CallHandle.decode(value) == nil)
    }

    // MARK: - CallContactMatch: the spoken name Siri resolves

    static let chats: [(name: String, chatId: Int)] = [
        ("Nora", 10), ("Walt", 11), ("Sam", 12), ("sam ", 13), ("Noraline", 14),
    ]

    @Test func matchesOneExactName() {
        #expect(CallContactMatch.match(spoken: "Walt", in: Self.chats) == .one(chatId: 11))
    }

    @Test func matchIgnoresCaseAndWhitespace() {
        #expect(CallContactMatch.match(spoken: " nORA ", in: Self.chats) == .one(chatId: 10))
    }

    @Test func severalMatchesAskWhich() {
        #expect(CallContactMatch.match(spoken: "Sam", in: Self.chats) == .several(chatIds: [12, 13]))
    }

    @Test(arguments: ["Mick", "Nor", "Nora Bell", "", "  "])
    func noWholeNameIsNone(_ spoken: String) {
        #expect(CallContactMatch.match(spoken: spoken, in: Self.chats) == .none)
    }

    @Test func noChatsIsNone() {
        #expect(CallContactMatch.match(spoken: "Nora", in: []) == .none)
    }

    // MARK: - donations: deleting a chat deletes "ACCOUNT.CHAT"

    @Test func donationIdentifierIsWhatChatDeletionDeletes() {
        #expect(StartCallIntentHandler.donationIdentifier(accountId: 2, chatId: 31) == "2.31")
    }
}
