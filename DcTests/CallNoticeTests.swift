import Foundation
import Testing
import UserNotifications
@testable import DcCore
@testable import deltachat_ios

private let call: [String: Any] = ["event_id": 2550, "account_id": 2, "message_id": 34, "place_call_info": "an offer", "has_video": false]
private let now = Date()

private func kept(_ age: TimeInterval = 0, _ more: [String: Any] = [:]) -> [String: Any] {
    call.merging(["at": now.timeIntervalSince1970 - age]) { $1 }.merging(more) { $1 }
}

/// Without CallKit, core's event for a call posts a notice with the ringtone, and a simulator that allows notices sounds it.
private let soundsNoNotice = ConditionTrait.enabled("This simulator allows notices, and the test would ring in the room") {
    await UNUserNotificationCenter.current().notificationSettings().authorizationStatus != .authorized
}

/// A call the extension could not hand to CallKit: it has a notice, and the app rings it once.
struct CallNoticeTests {
    @Test(arguments: [(0.0, true), (119, true), (121, false), (-119, true), (-121, false)])
    func aCallRingsForTwoMinutes(age: TimeInterval, live: Bool) {
        #expect(CallHandOver.isLive(kept(age), now: now) == live)
        #expect(!CallHandOver.isLive(call, now: now), "with no time in it, it is of an older build")
    }

    // MARK: - an app that a push has woken

    @Test func aPushThatShowsSomethingIsTheExtensionsToFetch() {
        let words: [String: Any] = ["title": "New messages", "body": "You have new messages"]
        #expect(CallHandOver.startsTheExtension(["aps": ["alert": words, "mutable-content": 1, "content-available": 1]]))
        #expect(!CallHandOver.startsTheExtension(["aps": ["content-available": 1]]), "the relay's quiet push wakes the app alone")
        #expect(!CallHandOver.startsTheExtension(["aps": ["alert": words, "content-available": 1]]), "shown as it is")
        #expect(!CallHandOver.startsTheExtension(["aps": ["alert": words, "mutable-content": 0]]))
        #expect(!CallHandOver.startsTheExtension(["aps": ["mutable-content": 1]]))
        #expect(!CallHandOver.startsTheExtension([:]))
    }

    @Test func theWokenAppRingsWhatCallKitRefusedAndWaitsForTheRest() {
        func look(_ payload: [String: Any]?, _ extensionRuns: Bool) -> CallHandOver.Look {
            CallHandOver.look(payload, extensionRuns: extensionRuns, now: now)
        }
        #expect(look(nil, false) == .none)
        #expect(look(nil, true) == .wait, "its fetch may still bring a call")
        #expect(look(kept(), true) == .wait, "CallKit may still take it")
        #expect(look(kept(3, ["asked": now.timeIntervalSince1970 - 1]), false) == .wait, "CallKit is being asked")
        #expect(look(kept(9, ["asked": now.timeIntervalSince1970 - 4]), false) == .ring, "the extension died asking")
        #expect(look(kept(3, ["asked": now.timeIntervalSince1970 - 1, "refused": true]), false) == .ring)
        #expect(look(kept(3, ["refused": true]), true) == .ring, "another push has the extension run again")
        #expect(look(kept(20), false) == .ring, "the extension died with it")
        #expect(look(kept(121, ["refused": true]), false) == .none)
    }

    // MARK: - the notice

    @Test func aTapAnswersTheCallOfItsNotice() {
        func tap(ringing: (msgId: Int?, accountId: Int)? = nil, _ payload: [String: Any]? = nil) -> CallHandOver.Tap {
            CallHandOver.tapped(msgId: 34, accountId: 2, ringing: ringing, kept: payload, now: now)
        }
        #expect(tap(ringing: (34, 2)) == .answer)
        #expect(tap(ringing: (34, 2), kept()) == .answer, "one call, rung once")
        #expect(tap(kept()) == .ringAndAnswer)
        #expect(tap(ringing: (34, 1)) == .nothing, "the same number in another profile")
        #expect(tap(ringing: (nil, 2)) == .nothing, "an outgoing call not placed yet")
        #expect(tap(kept(121)) == .nothing)
        #expect(tap(kept(0, ["message_id": 33])) == .nothing)
        #expect(tap() == .nothing)
    }

    @Test func aNoticeIsKnownByItsCall() {
        let content = UNMutableNotificationContent()
        content.userInfo = ["account_id": 2, "chat_id": 12, "message_id": 34]
        #expect(!content.isCallNotice(msgId: 34, accountId: 2), "the missed call's line stays")
        content.userInfo["answer_call"] = true
        #expect(content.isCallNotice(msgId: 34, accountId: 2))
        #expect(!content.isCallNotice(msgId: 35, accountId: 2))
        #expect(!content.isCallNotice(msgId: 34, accountId: 1))
    }

    @Test func theNoticeRingsAndKeepsWhatATapNeeds() {
        let content = UNMutableNotificationContent()
        content.title = "Kin Test"
        content.body = "Audio call"
        content.badge = 3
        content.userInfo = ["account_id": 2, "chat_id": 12, "message_id": 34, "answer_call": true]
        let notice = content.asCall(hasVideo: false)
        #expect(notice.title == "Kin Test")
        #expect(notice.body == "Audio call")
        #expect(notice.badge == 3)
        #expect(notice.sound == .defaultRingtone)
        #expect(notice.interruptionLevel == .active, "no louder than a call: a Focus silences both")
        #expect(notice.isCallNotice(msgId: 34, accountId: 2))
        #expect(notice.userInfo["chat_id"] as? Int == 12)
    }

    @Test func aCallTheSystemRefusedIsEndedByTheApp() {
        #expect(DcCall.systemEnds(usesCallKit: true, systemRefusedIt: false))
        #expect(!DcCall.systemEnds(usesCallKit: true, systemRefusedIt: true), "as in a Focus: the system does not know it")
        #expect(!DcCall.systemEnds(usesCallKit: false, systemRefusedIt: false))
        #expect(!DcCall.systemEnds(usesCallKit: false, systemRefusedIt: true))
    }

    @Test func theNoticeNamesTheChatAsTheAppDoes() {
        #expect(CallHandOver.handle(accountId: 2, chatId: 12) == CallHandle.encode(accountId: 2, chatId: 12))
    }
}

/// The background's last seconds, by the log of a call that was not heard: iOS gave 28 seconds.
struct LastSecondsTests {
    @Test(arguments: [(28.0, true), (16, true), (15.9, false), (13, false), (0, false)])
    func aPushIsTakenOnlyWithTimeToFetchIt(remaining: TimeInterval, takes: Bool) {
        #expect(LastSeconds.takesAPush(remaining: remaining, inACall: false) == takes)
        #expect(LastSeconds.takesAPush(remaining: remaining, inACall: true), "a call's network must not go")
    }

    @Test func thePushThatWasTakenIsWaitedFor() {
        func stops(_ remaining: TimeInterval, pushed ago: TimeInterval? = nil, inACall: Bool = false) -> Bool {
            LastSeconds.mustStop(remaining: remaining, pushedAt: ago.map { now - $0 }, inACall: inACall, now: now)
        }
        #expect(!stops(10))
        #expect(stops(9.9))
        #expect(!stops(8.7, pushed: 4), "here the network was closed on a call")
        #expect(stops(8.7, pushed: 10))
        #expect(!stops(8.7, inACall: true))
        #expect(stops(5.9, pushed: 1), "iOS ends an app that does not close in time")
        #expect(stops(5.9, inACall: true))
    }

    /// What is taken at the last moment still has its ten seconds.
    @Test func whatIsTakenCanBeFetched() {
        let least = LastSeconds.fetch + LastSeconds.last
        #expect(LastSeconds.takesAPush(remaining: least, inACall: false))
        for second in 0..<10 {
            #expect(!LastSeconds.mustStop(remaining: least - Double(second), pushedAt: now - Double(second), inACall: false, now: now))
        }
    }
}

/// The kept call is in the defaults the app and the extension share: one test at a time, as DcTests runs them.
/// CallKit does not run on the simulator (canUseCallKit), so its answers are made here.
extension DcTests {
    private struct NoRight: LocalizedError {
        var errorDescription: String? { "error 2" }
    }

    private func nothingKept() {
        UserDefaults.shared?.removeObject(forKey: UserDefaults.incomingCallPayloadKey)
    }

    // MARK: - the extension asks CallKit

    @Test func aCallThatCallKitTakesIsNotKept() async throws {
        nothingKept()
        defer { nothingKept() }
        CallHandOver.keep(call)
        let asked = try #require(CallHandOver.toAsk())
        let answer = await CallHandOver.ask(asked) { payload, done in
            #expect(payload["place_call_info"] as? String == "an offer")
            done(nil)
        }
        #expect(answer == .taken)
        #expect(CallHandOver.kept == nil)
    }

    @Test func aRefusedCallIsTheAppsAndIsNotAskedAboutAgain() async throws {
        nothingKept()
        defer { nothingKept() }
        CallHandOver.keep(call)
        #expect(CallHandOver.look(CallHandOver.kept, extensionRuns: false) == .ring)
        let asked = try #require(CallHandOver.toAsk())
        #expect(CallHandOver.look(CallHandOver.kept, extensionRuns: false) == .wait, "the app leaves it to CallKit")
        let answer = await CallHandOver.ask(asked) { $1(NoRight()) }
        #expect(answer == .refused("error 2"))
        #expect(CallHandOver.isKept(asked))
        #expect(CallHandOver.toAsk() == nil, "the next push must not bring the notice again")
        #expect(CallHandOver.look(CallHandOver.kept, extensionRuns: false) == .ring)
    }

    @Test func aCallKitThatNeverAnswersHasRefused() async {
        nothingKept()
        defer { nothingKept() }
        CallHandOver.keep(call)
        let answer = await CallHandOver.ask(call, patience: 0.2) { _, done in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { done(nil) } // too late, and no second resume
        }
        #expect(answer == .refused("no answer in 0.2 s"))
        #expect(CallHandOver.isKept(call))
        try? await Task.sleep(nanoseconds: 600_000_000)
    }

    @Test func aCallTheAppTookFirstIsNotBroughtToCallKit() async throws {
        nothingKept()
        defer { nothingKept() }
        CallHandOver.keep(call)
        let asked = try #require(CallHandOver.toAsk())
        #expect(CallHandOver.take() != nil)
        let answer = await CallHandOver.ask(asked) { _, _ in Issue.record("CallKit was asked") }
        #expect(answer == .appHasIt)
        #expect(CallHandOver.kept == nil)
    }

    @Test func aCallTheAppTookMeanwhileIsNotKeptAgain() async {
        nothingKept()
        defer { nothingKept() }
        CallHandOver.keep(call)
        let answer = await CallHandOver.ask(call) { _, done in
            #expect(CallHandOver.take() != nil)
            done(NoRight())
        }
        #expect(answer == .refused("error 2"))
        #expect(!CallHandOver.isKept(call))
        #expect(CallHandOver.kept == nil)
    }

    // MARK: - the kept call

    @Test func aCallThatIsOverTakesOnlyItselfAway() throws {
        nothingKept()
        defer {
            nothingKept()
            UserDefaults.shared?.removeObject(forKey: CallHandOver.overKey)
        }
        CallHandOver.keep(call)
        CallHandOver.over(msgId: 33, accountId: 2, accepted: false)
        #expect(CallHandOver.kept != nil, "an older call ended: the newer one is kept")
        CallHandOver.over(msgId: 34, accountId: 2, accepted: true)
        #expect(CallHandOver.kept == nil)
        let over = try #require(CallHandOver.lastOver())
        #expect(over.msgId == 34)
        #expect(over.accountId == 2)
        #expect(over.accepted)
        #expect(CallHandOver.lastOver(now: Date() + 61) == nil, "told too late to mean the call that rings")
    }

    @Test func aKeptCallIsHandedOutOnce() {
        nothingKept()
        defer { nothingKept() }
        CallHandOver.keep(call)
        #expect(CallHandOver.take()?["message_id"] as? Int == 34)
        #expect(CallHandOver.take() == nil)
    }

    @Test func aCallNobodyRingsAnyMoreIsNotHandedOut() {
        nothingKept()
        defer { nothingKept() }
        CallHandOver.keep(call, now: Date() - 121)
        #expect(CallHandOver.toAsk() == nil)
        #expect(CallHandOver.take() == nil)
        #expect(CallHandOver.kept == nil, "and it is gone")
    }

    @Test func onlyTheCallThatEndedIsForgotten() {
        nothingKept()
        defer { nothingKept() }
        CallHandOver.keep(call)
        CallHandOver.forget(msgId: 35, accountId: 2)
        CallHandOver.forget(msgId: 34, accountId: 1)
        #expect(CallHandOver.kept != nil)
        CallHandOver.forget(msgId: 34, accountId: 2)
        #expect(CallHandOver.kept == nil)
    }

    @Test @MainActor func aTapOnTheNoticeAnswersTheKeptCall() async throws {
        let chatId = try chatWithAPerson()
        let line = context.newMessage(viewType: DC_MSG_TEXT)
        line.text = "In place of the call's message"
        let msgId = context.sendMessage(chatId: chatId, message: line)
        let ended = { NotificationCenter.default.post(name: Event.callEnded, object: nil, userInfo: ["account_id": self.context.id, "message_id": msgId]) }
        nothingKept()
        defer {
            ended()
            nothingKept()
        }

        CallHandOver.keep(["account_id": context.id, "message_id": msgId + 1, "place_call_info": "no offer"])
        CallManager.shared.answerFromNotice(msgId: msgId, accountId: context.id)
        #expect(!CallManager.shared.isCalling(), "another call's notice")

        CallHandOver.keep(["account_id": context.id, "message_id": msgId, "place_call_info": "no offer"])
        CallManager.shared.answerFromNotice(msgId: msgId, accountId: context.id)
        #expect(CallManager.shared.isCalling())
        #expect(CallHandOver.kept == nil)
        let shown = try #require(CallWindow.shared?.callViewController?.call)
        #expect(shown.messageId == msgId)
        #expect(shown.chatId == chatId)

        // the app may start with the kept call in the same moment: it stays one call
        CallHandOver.keep(["account_id": context.id, "message_id": msgId, "place_call_info": "no offer"])
        DcAccounts.shared.sendQueuedCallPayload()
        #expect(CallWindow.shared?.callViewController?.call.uuid == shown.uuid)

        ended()
        #expect(!CallManager.shared.isCalling())
    }

    /// A call placed from the car with the phone locked: the app stays in the background, its network closed.
    /// A call is on here, so only the network is seen to and no second call is placed.
    @Test @MainActor func aCallWePlaceOpensTheNetwork() async throws {
        let chatId = try chatWithAPerson()
        let line = context.newMessage(viewType: DC_MSG_TEXT)
        line.text = "In place of the call's message"
        let msgId = context.sendMessage(chatId: chatId, message: line)
        let wasRunning = UserDefaults.mainIoRunning
        nothingKept()
        defer {
            NotificationCenter.default.post(name: Event.callEnded, object: nil, userInfo: ["account_id": context.id, "message_id": msgId])
            UserDefaults.setMainIoRunning(wasRunning)
            nothingKept()
        }
        CallHandOver.keep(["account_id": context.id, "message_id": msgId, "place_call_info": "no offer"])
        CallManager.shared.answerFromNotice(msgId: msgId, accountId: context.id)
        let shown = try #require(CallWindow.shared?.callViewController?.call)

        UserDefaults.setMainIoRunning(false)
        let asked = Date()
        CallManager.shared.placeOutgoingCall(dcContext: context, dcChat: context.getChat(chatId: chatId), hasVideoInitially: false)
        #expect(UserDefaults.mainIoRunning)
        #expect(try #require(CallManager.shared.ioStartedForACallAt) >= asked)
        let marks = UserDefaults.shared?.array(forKey: UserDefaults.debugArrayKey) as? [String]
        #expect(marks?.last?.contains("☎️PLACED") == true, "the log says that the call opened the network")
        #expect(CallWindow.shared?.callViewController?.call.uuid == shown.uuid)
    }

    /// Core tells the app of every call: of the one it rings already, a moment late, and of a second one.
    /// Neither takes the place of the call that is on.
    @Test(soundsNoNotice) @MainActor func aCallsEventLeavesTheCallThatIsOn() async throws {
        let chatId = try chatWithAPerson()
        let ids = ["In place of the call's message", "In place of a second call's"].map { text in
            let line = context.newMessage(viewType: DC_MSG_TEXT)
            line.text = text
            return context.sendMessage(chatId: chatId, message: line)
        }
        let (msgId, second) = (ids[0], ids[1])
        let ended = { (id: Int) in
            NotificationCenter.default.post(name: Event.callEnded, object: nil, userInfo: ["account_id": self.context.id, "message_id": id])
        }
        nothingKept()
        defer {
            ended(msgId)
            ended(second)
            nothingKept()
        }

        CallHandOver.keep(["account_id": context.id, "message_id": msgId, "place_call_info": "no offer"])
        CallManager.shared.answerFromNotice(msgId: msgId, accountId: context.id)
        let shown = try #require(CallWindow.shared?.callViewController?.call)

        for id in [msgId, second] {
            NotificationCenter.default.post(name: Event.incomingCall, object: nil, userInfo: [
                "account_id": context.id, "message_id": id, "place_call_info": "no offer", "has_video": false,
            ])
        }
        #expect(CallWindow.shared?.callViewController?.call.uuid == shown.uuid)

        ended(second)
        #expect(CallManager.shared.isCalling(), "the second call's end is not the end of the one that is on")
        ended(msgId)
        #expect(!CallManager.shared.isCalling(), "and that one ends by its own")
    }
}
