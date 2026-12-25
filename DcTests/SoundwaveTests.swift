import Foundation
import Testing
@testable import deltachat_ios

struct SoundwaveTests {
    private func callable(isMultiUser: Bool = false, isSelfTalk: Bool = false, isDeviceTalk: Bool = false,
                          canSend: Bool = true, isKeyContact: Bool = true) -> Bool {
        Soundwave.callable(isMultiUser: isMultiUser, isSelfTalk: isSelfTalk, isDeviceTalk: isDeviceTalk,
                           canSend: canSend, isKeyContact: isKeyContact)
    }

    @Test func aKeyContactHeCanWriteToIsCallable() {
        #expect(callable())
    }

    @Test func aGroupIsNotCallable() {
        #expect(!callable(isMultiUser: true))
    }

    @Test func savedMessagesIsNotCallable() {
        #expect(!callable(isSelfTalk: true))
    }

    @Test func theDeviceChatIsNotCallable() {
        #expect(!callable(isDeviceTalk: true))
    }

    @Test func aChatHeCannotWriteToIsNotCallable() {
        #expect(!callable(canSend: false))
    }

    @Test func aContactWithoutAKeyIsNotCallable() {
        #expect(!callable(isKeyContact: false))
    }

    @Test func anEmptyBoxHoldsTheButtonInChatAndInSession() {
        for tab in [ContactTab.chat, .session] {
            #expect(Soundwave.place(callable: true, tab: tab, boxShown: true, draftCanSend: false, editingMessage: false) == .inputBar)
        }
    }

    @Test func guideAndArtifactsHaveNoBoxAndNoButton() {
        for tab in [ContactTab.guide, .artifacts] {
            #expect(Soundwave.place(callable: true, tab: tab, boxShown: true, draftCanSend: false, editingMessage: false) == Soundwave.Place.none)
        }
        #expect(ContactTab.allCases.filter(\.hasBox) == [.chat, .session])
    }

    @Test func somethingToSendTurnsItGreyInItsPlace() {
        for tab in ContactTab.allCases {
            let place = Soundwave.place(callable: true, tab: tab, boxShown: true, draftCanSend: true, editingMessage: false)
            #expect(place == (tab.hasBox ? .grey : Soundwave.Place.none))
        }
    }

    @Test func editingHidesIt() {
        for tab in ContactTab.allCases {
            for words in [false, true] { // the old message's words are in the box
                #expect(Soundwave.place(callable: true, tab: tab, boxShown: true, draftCanSend: words, editingMessage: true) == Soundwave.Place.none)
            }
        }
    }

    @Test func withoutTheMessageBoxThereIsNoButton() {
        // search and select: another bar is where the message box was
        for tab in ContactTab.allCases {
            for words in [false, true] {
                #expect(Soundwave.place(callable: true, tab: tab, boxShown: false, draftCanSend: words, editingMessage: false) == Soundwave.Place.none)
            }
        }
    }

    @Test func theMessageBoxComingBackStartsTheDeadTime() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 0)
        button.show(.none, at: 40) // select mode: the box is gone
        button.show(.inputBar, at: 50) // Cancel: it is back
        #expect(!button.rings(at: 50.2))
        #expect(button.rings(at: 51))
    }

    @Test func notCallableHasNoPlaceAnywhere() {
        for tab in ContactTab.allCases {
            for words in [false, true] {
                #expect(Soundwave.place(callable: false, tab: tab, boxShown: true, draftCanSend: words, editingMessage: false) == Soundwave.Place.none)
            }
        }
    }

    @Test func neverShownDoesNotRing() {
        var button = Soundwave.Guard()
        #expect(!button.rings(at: 100))
        button.sent(at: 100)
        #expect(!button.rings(at: 200))
    }

    @Test func aDoubleTapOnSendDoesNotRing() {
        var button = Soundwave.Guard()
        button.show(.grey, at: 10)
        button.sent(at: 20)
        button.show(.inputBar, at: 20.05)
        #expect(!button.rings(at: 20.3))
        #expect(button.rings(at: 21.05))
    }

    @Test func comingBackFromGuideStartsTheDeadTime() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 0)
        #expect(button.rings(at: 5))
        button.show(.none, at: 5) // Guide: no box
        button.show(.inputBar, at: 8) // Session: the box, under the thumb anew
        #expect(!button.rings(at: 8.2))
        #expect(button.rings(at: 9))
    }

    @Test func theDeadTimeIsOneSecond() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 0)
        #expect(!button.rings(at: 0.99))
        #expect(button.rings(at: 1))
    }

    @Test func theSamePlaceAgainDoesNotStartTheDeadTimeAgain() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 0)
        button.show(.inputBar, at: 5)
        #expect(button.rings(at: 5.2))
    }

    @Test func aSendStartsTheDeadTimeWithNoChangeOfPlace() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 0)
        button.sent(at: 10)
        #expect(!button.rings(at: 10.5))
        #expect(button.rings(at: 11))
    }

    @Test func aClockThatWentBackDoesNotRing() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 10)
        #expect(!button.rings(at: 5))
    }

    @Test func noPlaceNeverRings() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 0)
        button.show(.none, at: 10)
        #expect(!button.rings(at: 100))
    }

    @Test func greyNeverRings() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 0)
        button.show(.grey, at: 10)
        #expect(!button.rings(at: 100))
    }

    @Test func turningGoldStartsTheDeadTime() {
        var button = Soundwave.Guard()
        button.show(.grey, at: 0)
        button.show(.inputBar, at: 50) // the last word was deleted
        #expect(!button.rings(at: 50.9))
        #expect(button.rings(at: 51))
    }

    @Test func theBoxMovingWithTheKeyboardStartsTheDeadTime() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 0)
        #expect(button.rings(at: 20))
        button.moved(at: 20)
        #expect(!button.rings(at: 20.9))
        #expect(button.rings(at: 21))
    }

    @Test func aDoubleTapOnSendOpensNoRecorder() {
        var button = Soundwave.Guard()
        #expect(button.records(at: 0), "before any send the microphone listens at once")
        button.show(.grey, at: 10)
        button.sent(at: 20)
        button.show(.inputBar, at: 20.05)
        #expect(!button.records(at: 20.3))
        #expect(!button.records(at: 20.99))
        #expect(button.records(at: 21))
    }

    @Test func theMicrophoneIsDeafAfterASendAlone() {
        var button = Soundwave.Guard()
        button.show(.inputBar, at: 10)
        button.moved(at: 20)
        button.rang(at: 30)
        for now in [10.1, 20.1, 30.1] {
            #expect(button.records(at: now))
        }
    }

    @Test func aRingStartsTheDeadTimeAgain() {
        var keeper = Soundwave.Guard()
        keeper.show(.inputBar, at: 10)
        #expect(keeper.rings(at: 11))
        keeper.rang(at: 11)
        #expect(!keeper.rings(at: 11.3), "the second tap of a double tap on the button")
        #expect(keeper.rings(at: 12))
    }
}
