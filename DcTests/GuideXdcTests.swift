import Foundation
import Testing
@testable import deltachat_ios

struct GuideXdcTests {
    private let bundled = Data("the bundled guide".utf8)
    private let other = Data("another app, size".utf8) // the bundle's size, other bytes

    private func candidate(_ id: Int, _ data: Data) -> GuideXdc.Candidate {
        GuideXdc.Candidate(id: id, size: data.count, bytes: { data })
    }

    @Test func noneInAChatWithNoApps() {
        #expect(GuideXdc.pick([], bundled: bundled) == nil)
    }

    @Test func noneWhenNoFileIsTheBundle() {
        #expect(other.count == bundled.count)
        #expect(GuideXdc.pick([candidate(4, other), candidate(9, Data("short".utf8))], bundled: bundled) == nil)
    }

    @Test func theNewestOfTwoGuides() {
        // oldest first, as the core lists a chat's media
        let picked = GuideXdc.pick([candidate(4, bundled), candidate(7, other), candidate(9, bundled)], bundled: bundled)
        #expect(picked == 9)
    }

    @Test func aNewerAppOfTheSameSizeIsNotTheGuide() {
        #expect(GuideXdc.pick([candidate(4, bundled), candidate(9, other)], bundled: bundled) == 4)
    }

    @Test func aFileThatCannotBeReadIsNotTheGuide() {
        let unreadable = GuideXdc.Candidate(id: 9, size: bundled.count, bytes: { nil })
        #expect(GuideXdc.pick([candidate(4, bundled), unreadable], bundled: bundled) == 4)
    }

    @Test func bytesOfAnotherSizeAreNeverRead() {
        var reads = 0
        let big = GuideXdc.Candidate(id: 9, size: bundled.count + 1, bytes: { reads += 1; return nil })
        #expect(GuideXdc.pick([big], bundled: bundled) == nil)
        #expect(reads == 0)
    }

    @Test func aMemoLooksOnceForTheSameMessages() {
        var memo = GuideXdc.Memo(), looks = 0
        for _ in 1...3 {
            #expect(memo.answer(for: [4, 9], look: { looks += 1; return $0.last }) == 9)
        }
        #expect(looks == 1)
    }

    @Test func aMemoRemembersThatThereIsNone() {
        var memo = GuideXdc.Memo(), looks = 0
        for _ in 1...3 {
            #expect(memo.answer(for: [], look: { _ in looks += 1; return nil }) == nil)
        }
        #expect(looks == 1)
    }

    @Test func aMemoLooksAgainWhenAMessageComesOrGoes() {
        var memo = GuideXdc.Memo()
        #expect(memo.answer(for: [4], look: { _ in nil }) == nil)
        #expect(memo.answer(for: [4, 9], look: { _ in 9 }) == 9) // the guide came
        #expect(memo.answer(for: [4], look: { _ in nil }) == nil) // and was deleted
    }
}
