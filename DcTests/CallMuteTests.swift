import CallKit
import DcCore
import Testing
import UIKit
@testable import deltachat_ios

private var answersKey: UInt8 = 0

private final class SpyMute: CXSetMutedCallAction {
    // not a stored property: init(call:muted:) is not a designated one, so
    // Swift would leave it unset and the first append would crash
    var answers: [String] {
        get { objc_getAssociatedObject(self, &answersKey) as? [String] ?? [] }
        set { objc_setAssociatedObject(self, &answersKey, newValue, .OBJC_ASSOCIATION_COPY_NONATOMIC) }
    }

    override func fulfill() {
        answers.append("fulfilled")
    }

    override func fail() {
        answers.append("failed")
    }
}

private final class SpyController: CXCallController {
    var asked: [String]
    var actions: [CXSetMutedCallAction] = []
    let error: Error?

    init(error: Error? = nil) {
        asked = []
        self.error = error
        super.init(queue: .main)
    }

    override func request(_ transaction: CXTransaction, completion: @escaping (Error?) -> Void) {
        for case let action as CXSetMutedCallAction in transaction.actions {
            asked.append("\(action.callUUID) \(action.isMuted)")
            actions.append(action)
        }
        completion(error)
    }
}

// incoming with no offer: its screen loads and places nothing
private func someCall(contextId: Int = 0, chatId: Int = 0) -> DcCall {
    return DcCall(contextId: contextId, chatId: chatId, uuid: UUID(), direction: .incoming, hasVideoInitially: false)
}

/// The call screen's mute and the system's are one. CallKit itself does not run
/// on the simulator (canUseCallKit), so the action and the controller are spies.
struct CallMuteTests {
    @Test func theSystemsMuteIsAnsweredAndTaken() {
        let call = someCall()
        for muted in [true, false] {
            let action = SpyMute(call: call.uuid, muted: muted)
            DcCall.answer(action, current: call)
            #expect(action.answers == ["fulfilled"])
            #expect(call.isMuted == muted)
        }
    }

    @Test func aMuteForAnotherCallIsRefused() {
        let current = someCall()
        for current in [current, nil] {
            let action = SpyMute(call: UUID(), muted: true)
            DcCall.answer(action, current: current)
            #expect(action.answers == ["failed"])
        }
        #expect(!current.isMuted)
    }

    @Test func theButtonMutesAndTellsTheSystem() {
        let call = someCall()
        let controller = SpyController()
        call.setMuted(true, tell: controller)
        #expect(call.isMuted)
        call.setMuted(false, tell: controller)
        #expect(!call.isMuted)
        #expect(controller.asked == ["\(call.uuid) true", "\(call.uuid) false"])
    }

    @Test func theButtonMutesWhenTheSystemRefusesOrIsNotThere() {
        let refuses = SpyController(error: CXErrorCodeRequestTransactionError(.unknownCallUUID))
        for controller in [refuses, nil] {
            let call = someCall()
            call.setMuted(true, tell: controller)
            #expect(call.isMuted)
        }
    }

    /// The action as the system brings it back: a copy, with its uuid.
    private func back(_ action: CXSetMutedCallAction) throws -> SpyMute {
        let data = try NSKeyedArchiver.archivedData(withRootObject: action, requiringSecureCoding: true)
        let copy = try #require(try NSKeyedUnarchiver.unarchivedObject(ofClass: CXSetMutedCallAction.self, from: data))
        object_setClass(copy, SpyMute.self) // it adds no stored property
        return try #require(copy as? SpyMute)
    }

    /// Two quick taps, unmute then mute: the system brings the first back after
    /// the second.
    @Test func anOldTapComingBackDoesNotOpenTheMicrophone() throws {
        let call = someCall()
        let controller = SpyController()
        for muted in [true, false, true] {
            call.setMuted(muted, tell: controller)
        }
        for action in controller.actions {
            let action = try back(action)
            DcCall.answer(action, current: call)
            #expect(action.answers == ["fulfilled"])
            #expect(call.isMuted)
        }
        // ours are done with: the lock screen's unmute is still taken
        DcCall.answer(SpyMute(call: call.uuid, muted: false), current: call)
        #expect(!call.isMuted)
    }

    /// Muted, then unmute in the car, and unmute and mute by the button before
    /// the car's reaches us: the system ends muted, and so do we.
    @Test func aPressInTheCarBeforeOursDoesNotOutliveOurs() throws {
        let call = someCall()
        let controller = SpyController()
        call.setMuted(true, tell: nil)
        for muted in [false, true] {
            call.setMuted(muted, tell: controller)
        }
        DcCall.answer(SpyMute(call: call.uuid, muted: false), current: call)
        for action in controller.actions {
            DcCall.answer(try back(action), current: call)
        }
        #expect(call.isMuted)
    }

    /// The delegate must have the method at all: without it nobody answers.
    @Test func theManagerTakesTheSystemsMute() {
        #expect(CallManager.shared.responds(to: NSSelectorFromString("provider:performSetMutedCallAction:")))
    }
}

// in DcTests for its account, whose cleanup would race with a suite of our own
extension DcTests {
    @Test @MainActor func theCallScreenFollowsTheMute() {
        let chat = context.createChatByContactId(contactId: Int(DC_CONTACT_ID_SELF))
        let call = someCall(contextId: context.id, chatId: chat)
        DcCall.answer(SpyMute(call: call.uuid, muted: true), current: call) // muted before the screen is there
        let screen = CallViewController(call: call)
        screen.loadViewIfNeeded()
        let button = screen.toggleMicrophoneButton
        #expect(!screen.isMicrophoneOn && !button.toggleState)

        DcCall.answer(SpyMute(call: call.uuid, muted: false), current: call)
        #expect(screen.isMicrophoneOn && button.toggleState)

        button.sendActions(for: .touchUpInside)
        #expect(call.isMuted && !screen.isMicrophoneOn && !button.toggleState)
        button.sendActions(for: .touchUpInside)
        #expect(!call.isMuted && screen.isMicrophoneOn && button.toggleState)
    }

    /// Told Don't Allow, the button may not say the microphone is on, nor turn it on.
    @Test @MainActor func aRefusedMicrophoneIsShownOffAndStaysOff() {
        let chat = context.createChatByContactId(contactId: Int(DC_CONTACT_ID_SELF))
        let call = someCall(contextId: context.id, chatId: chat)
        let screen = CallViewController(call: call)
        screen.loadViewIfNeeded()
        let button = screen.toggleMicrophoneButton
        #expect(screen.isMicrophoneOn && button.toggleState)

        screen.isMicrophoneRefused = true
        #expect(!call.isMuted && !screen.isMicrophoneOn && !button.toggleState)
        button.sendActions(for: .touchUpInside)
        #expect(!call.isMuted && !screen.isMicrophoneOn && !button.toggleState)
        for muted in [true, false] {
            DcCall.answer(SpyMute(call: call.uuid, muted: muted), current: call)
            #expect(!screen.isMicrophoneOn && !button.toggleState)
        }
    }
}
