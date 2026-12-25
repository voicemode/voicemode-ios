import Foundation
import Testing
@testable import deltachat_ios

struct SessionViewXdcTests {
    @Test func noneInAChatWithNoApps() {
        #expect(SessionViewXdc.pick([], name: { _ in "Session View" }) == nil)
    }

    @Test func noneWhenNoAppHasTheName() {
        let names = [4: "Guide", 9: "Session View 2"] // 7 cannot be read
        #expect(SessionViewXdc.pick([4, 7, 9], name: { names[$0] }) == nil)
    }

    @Test func theNewestOfTwoAndNoOlderAppIsRead() {
        let names = [4: "Session View", 7: "Session view", 9: "Settings"]
        var read: [Int] = []
        #expect(SessionViewXdc.pick([4, 7, 9], name: { read.append($0); return names[$0] }) == 7)
        #expect(read == [9, 7])
    }

    /// As the agent's side writes it in the manifest: "Session view: " and the seat's title.
    @Test func anAgentsOwnSessionViewIsFoundByItsNameAndTitle() {
        let names = [4: "Session view: Ada 13:05", 7: "Guide Trail"]
        #expect(SessionViewXdc.pick([4, 7], name: { names[$0] }) == 4)
    }

    @Test(arguments: ["Session View", "session view", "Session view: Theo 00:33", "Session View:"])
    func itsNames(_ name: String) { #expect(SessionViewXdc.isOurs(name)) }

    @Test(arguments: ["", "Session", "Session Viewer", "Session views: all", "My Session view", "Session view 2"])
    func anotherAppsNames(_ name: String) { #expect(!SessionViewXdc.isOurs(name)) }
}
