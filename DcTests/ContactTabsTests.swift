import Foundation
import Testing
@testable import deltachat_ios

struct ContactTabsTests {
    /// A one-to-one chat with a person, in an app that carries a guide.
    private var person: ContactTabs.Facts {
        var facts = ContactTabs.Facts()
        facts.guideBundled = true
        facts.canSend = true
        return facts
    }

    private var agent: ContactTabs.Facts {
        var facts = person
        facts.agent = true
        return facts
    }

    private var group: ContactTabs.Facts {
        var facts = person
        facts.isMultiUser = true
        return facts
    }

    /// Facts that would give all four tabs, but for what a test adds.
    private var everything: ContactTabs.Facts {
        var facts = agent
        facts.hasGuide = true
        facts.hasSessionView = true
        return facts
    }

    @Test func aPersonGetsTwo() {
        #expect(ContactTabs.tabs(person) == [.chat, .artifacts])
    }

    @Test func nothingKnownStillGivesChatAndArtifacts() {
        #expect(ContactTabs.tabs(ContactTabs.Facts()) == [.chat, .artifacts])
    }

    @Test func anAgentGetsAllFourInTheRowsOrder() {
        #expect(ContactTabs.tabs(agent) == [.chat, .session, .guide, .artifacts])
    }

    @Test func noNewGuideWithoutASend() {
        var facts = agent
        facts.canSend = false
        #expect(ContactTabs.tabs(facts) == [.chat, .session, .artifacts])
    }

    @Test func aGuideAlreadyThereNeedsNoSend() {
        var facts = agent
        facts.canSend = false
        facts.hasGuide = true
        #expect(ContactTabs.tabs(facts) == [.chat, .session, .guide, .artifacts])
    }

    @Test func aPersonWhoseChatHoldsAGuide() {
        var facts = person
        facts.hasGuide = true
        #expect(ContactTabs.tabs(facts) == [.chat, .guide, .artifacts])
    }

    @Test func aPersonWhoseChatHoldsASessionView() {
        var facts = person
        facts.hasSessionView = true
        #expect(ContactTabs.tabs(facts) == [.chat, .session, .artifacts])
    }

    @Test func noGuideUnlessTheAppCarriesOne() {
        var facts = everything
        facts.guideBundled = false
        #expect(ContactTabs.tabs(facts) == [.chat, .session, .artifacts])
    }

    @Test func aGroupWithAnAgent() {
        var facts = group
        facts.agent = true
        #expect(ContactTabs.tabs(facts) == [.chat, .guide, .artifacts])
    }

    @Test func aGroupWithoutAnAgent() {
        #expect(ContactTabs.tabs(group) == [.chat, .artifacts])
    }

    @Test func aGroupThatHoldsAGuideAndNoAgent() {
        var facts = group
        facts.hasGuide = true
        #expect(ContactTabs.tabs(facts) == [.chat, .guide, .artifacts])
    }

    @Test func aGroupNeverHasSession() {
        var facts = group
        facts.hasSessionView = true
        #expect(ContactTabs.tabs(facts) == [.chat, .artifacts])
    }

    @Test func savedMessagesGetsTwo() {
        var facts = everything
        facts.isSelfTalk = true
        #expect(ContactTabs.tabs(facts) == [.chat, .artifacts])
    }

    @Test func theDeviceChatGetsTwo() {
        var facts = everything
        facts.isDeviceTalk = true
        #expect(ContactTabs.tabs(facts) == [.chat, .artifacts])
    }

    @Test func aChannelGetsTwo() {
        var facts = everything
        facts.isChannel = true
        #expect(ContactTabs.tabs(facts) == [.chat, .artifacts])
    }

    @Test func aMailingListGetsTwo() {
        var facts = everything
        facts.isMailinglist = true
        #expect(ContactTabs.tabs(facts) == [.chat, .artifacts])
    }

    @Test func aRequestGetsTwoUntilHeAccepts() {
        // a stranger whose status says the words, and who sent a guide and a Session View
        var facts = everything
        facts.isContactRequest = true
        #expect(ContactTabs.tabs(facts) == [.chat, .artifacts])
    }

    @Test func theTabHeIsOnStaysInItsPlace() {
        // The guide is in front, and the agent turns into a person.
        #expect(ContactTabs.tabs(person, keeping: .guide) == [.chat, .guide, .artifacts])
    }

    @Test func theTabHeIsOnStaysEvenInAMailingList() {
        var facts = person
        facts.isMailinglist = true
        #expect(ContactTabs.tabs(facts, keeping: .session) == [.chat, .session, .artifacts])
    }

    @Test func keepingNothingAddsNothing() {
        #expect(ContactTabs.tabs(person, keeping: nil) == [.chat, .artifacts])
    }

    @Test func keepingATabAlreadyThereDoublesNothing() {
        #expect(ContactTabs.tabs(agent, keeping: .guide) == [.chat, .session, .guide, .artifacts])
        #expect(ContactTabs.tabs(person, keeping: .chat) == [.chat, .artifacts])
    }
}

/// The line over the message box in Session: what became of the message sent from there.
struct SentLineTests {
    private func sent(_ id: Int = 7, at now: TimeInterval = 100) -> SentLine {
        var line = SentLine()
        line.sent(id, at: now)
        return line
    }

    @Test func nothingSentNothingSaid() {
        #expect(SentLine().words(name: "Nina") == nil)
        #expect(SentLine().messageId == nil)
    }

    @Test func aSendSaysSendingUntilTheCoreSaysItHasLeft() {
        var line = sent()
        #expect(line.words(name: "Nina") == "Sending" && line.messageId == 7)
        line.heard(7, left: false, failed: false, at: 101)
        #expect(line.shows == .sending, "a word that says neither changes nothing")
        line.tick(at: 5000)
        #expect(line.shows == .sending, "with no network it has not left, however long")
        line.heard(7, left: true, failed: false, at: 5001)
        #expect(line.words(name: "Nina") == "Sent to Nina")
    }

    @Test func sentStaysThreeSecondsFromTheCoresWord() {
        var line = sent(at: 100)
        line.heard(7, left: true, failed: false, at: 110)
        line.tick(at: 112.9)
        #expect(line.shows == .sent, "three seconds from the word, not from the send")
        line.tick(at: 113)
        #expect(line.shows == .nothing && line.messageId == nil && line.words(name: "Nina") == nil)
    }

    @Test func aWordOnAnotherMessageChangesNothing() {
        var line = sent()
        line.heard(8, left: true, failed: false, at: 101)
        #expect(line.shows == .sending)
        line.heard(8, left: false, failed: true, at: 101)
        #expect(line.shows == .sending)
    }

    @Test func aFailureStaysUntilHeSendsAgainOrLeaves() {
        var line = sent()
        line.heard(7, left: false, failed: true, at: 101)
        #expect(line.words(name: "Nina") == "Not sent. It's in Chat")
        line.tick(at: 5000)
        #expect(line.shows == .failed, "it does not go by itself")
        line.heard(7, left: true, failed: false, at: 5001)
        #expect(line.shows == .failed)
        line.sent(9, at: 5002)
        #expect(line.shows == .sending && line.messageId == 9, "a new send takes the line")
        line.heard(7, left: false, failed: true, at: 5003)
        #expect(line.shows == .sending, "and the old message's word is no longer its")
        line.gone()
        #expect(line.shows == .nothing && line.messageId == nil)
    }

    @Test func aMessageCanFailAfterItWasSaidSent() {
        var line = sent()
        line.heard(7, left: true, failed: false, at: 101)
        line.heard(7, left: false, failed: true, at: 102)
        #expect(line.shows == .failed)
        line.tick(at: 200)
        #expect(line.shows == .failed)
    }

    @Test func leavingTheTabEndsWhateverItSaid() {
        var line = sent()
        line.gone()
        #expect(line.words(name: "Nina") == nil)
        line.heard(7, left: true, failed: false, at: 101)
        #expect(line.shows == .nothing, "and a late word brings nothing back")
    }
}

/// The gold dots: what is new on the tabs not in front.
struct TabNewsTests {
    private func after(on current: ContactTab, _ change: (inout TabNews) -> Void) -> Set<ContactTab> {
        var news = TabNews()
        change(&news)
        return news.dots(on: current, unread: 0)
    }

    @Test func nothingNewNoDots() {
        #expect(TabNews().dots(on: .chat, unread: 0).isEmpty)
    }

    @Test func anUnreadMessageLightsChatFromAnotherTab() {
        #expect(TabNews().dots(on: .guide, unread: 1) == [.chat])
        #expect(TabNews().dots(on: .chat, unread: 1).isEmpty, "never the tab in front")
    }

    @Test(arguments: [ContactTab.session, .guide]) func anAppWithATabOfItsOwnLightsThatTabAlone(_ home: ContactTab) {
        #expect(after(on: .chat) { $0.came(home: home, isArtifact: true, on: .chat) } == [home])
        #expect(after(on: .artifacts) { $0.came(home: home, isArtifact: true, on: .artifacts) } == [home])
        #expect(after(on: .chat) { $0.came(home: home, isArtifact: true, on: home) }.isEmpty, "it came before the person's eyes")
    }

    @Test func aPictureLightsArtifactsButNotInFrontOfChat() {
        #expect(after(on: .session) { $0.came(home: nil, isArtifact: true, on: .session) } == [.artifacts])
        #expect(after(on: .guide) { $0.came(home: nil, isArtifact: true, on: .chat) }.isEmpty, "the person saw it come, in the chat")
        #expect(after(on: .chat) { $0.came(home: nil, isArtifact: true, on: .artifacts) }.isEmpty)
    }

    @Test func wordsAloneLightNoTabButChat() {
        #expect(after(on: .guide) { $0.came(home: nil, isArtifact: false, on: .guide) }.isEmpty)
    }

    @Test func theGuideLightsWhenItMovesAndASessionViewNever() {
        #expect(after(on: .chat) { $0.updated(home: .guide, on: .chat) } == [.guide])
        #expect(after(on: .chat) { $0.updated(home: .guide, on: .guide) }.isEmpty)
        #expect(after(on: .chat) { $0.updated(home: .session, on: .chat) }.isEmpty)
        #expect(after(on: .chat) { $0.updated(home: nil, on: .chat) }.isEmpty)
    }

    @Test func openingATabPutsOutItsOwnDotAndNoOther() {
        var news = TabNews()
        news.updated(home: .guide, on: .chat)
        news.came(home: .session, isArtifact: true, on: .chat)
        news.opened(.guide)
        #expect(news.dots(on: .guide, unread: 0) == [.session])
        #expect(news.dots(on: .chat, unread: 0) == [.session], "and it stays out when the person leaves")
    }
}

/// The card that says hello to the tabs.
struct HelloTabsTests {
    private let agents: [ContactTab] = [.chat, .session, .guide, .artifacts]

    @Test func itIsDueTheFirstTimeAnAgentIsOpened() {
        #expect(HelloTabs.isDue(said: false, tabs: agents, onCall: false, covered: false))
    }

    @Test func neverTwice() {
        #expect(!HelloTabs.isDue(said: true, tabs: agents, onCall: false, covered: false))
    }

    @Test func neverWithAPersonOrAGroup() {
        #expect(!HelloTabs.isDue(said: false, tabs: [.chat, .artifacts], onCall: false, covered: false))
        #expect(!HelloTabs.isDue(said: false, tabs: [.chat, .guide, .artifacts], onCall: false, covered: false))
    }

    @Test func neverOverACallNorOverAnotherScreen() {
        #expect(!HelloTabs.isDue(said: false, tabs: agents, onCall: true, covered: false))
        #expect(!HelloTabs.isDue(said: false, tabs: agents, onCall: false, covered: true))
    }
}
