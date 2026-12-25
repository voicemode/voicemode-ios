import Foundation
import Testing
@testable import deltachat_ios

struct OneButtonTargetTests {
    /// A defaults suite of its own, so no test reads another's value or the app's.
    private func freshDefaults() throws -> UserDefaults {
        let name = "OneButtonTargetTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func noneUntilSaved() throws {
        let defaults = try freshDefaults()
        #expect(OneButtonTarget.load(from: defaults) == nil)
        #expect(!OneButtonTarget.isTarget(accountId: 1, chatId: 13, in: defaults))
    }

    @Test(arguments: [(1, 13), (2, 10), (7, 4_294_967_295)])
    func roundTrips(accountId: Int, chatId: Int) throws {
        let defaults = try freshDefaults()
        OneButtonTarget.save(accountId: accountId, chatId: chatId, to: defaults)
        let target = try #require(OneButtonTarget.load(from: defaults))
        #expect(target.accountId == accountId)
        #expect(target.chatId == chatId)
    }

    @Test func savedAsACallHandle() throws {
        let defaults = try freshDefaults()
        OneButtonTarget.save(accountId: 1, chatId: 13, to: defaults)
        #expect(defaults.string(forKey: OneButtonTarget.key) == "dc:1:13")
    }

    @Test func isTargetNamesOnlyTheSavedChat() throws {
        let defaults = try freshDefaults()
        OneButtonTarget.save(accountId: 1, chatId: 13, to: defaults)
        #expect(OneButtonTarget.isTarget(accountId: 1, chatId: 13, in: defaults))
        #expect(!OneButtonTarget.isTarget(accountId: 1, chatId: 12, in: defaults))
        #expect(!OneButtonTarget.isTarget(accountId: 2, chatId: 13, in: defaults))
    }

    @Test func clearLeavesNone() throws {
        let defaults = try freshDefaults()
        OneButtonTarget.save(accountId: 1, chatId: 13, to: defaults)
        OneButtonTarget.clear(in: defaults)
        #expect(OneButtonTarget.load(from: defaults) == nil)
    }

    @Test(arguments: ["Nora", "dc:1", "dc:0:13", "dc:1:x", ""])
    func aValueThatDoesNotDecodeIsNone(value: String) throws {
        let defaults = try freshDefaults()
        defaults.set(value, forKey: OneButtonTarget.key)
        #expect(OneButtonTarget.load(from: defaults) == nil)
    }
}
