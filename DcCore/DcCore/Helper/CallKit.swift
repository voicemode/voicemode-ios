import Foundation
import Intents
import UserNotifications

#if targetEnvironment(simulator)
public let canUseCallKit = false
#else
public let canUseCallKit = true
#endif

/// fm: a call that comes while the app is away goes from the notification extension to CallKit, and from there
/// to the app. CallKit takes it only with Apple's filtering right. Refused, the call is kept: its notice stands
/// on the lock screen, and the app rings it when a push wakes it, when it is opened, or when the notice is tapped.
///
/// The kept call is the payload the extension made of the event, in the defaults that both processes read.
public enum CallHandOver {
    /// The caller's side gives up after this time: the core's RINGING_SECONDS.
    static let ringing: TimeInterval = 120
    /// How long the extension waits for CallKit's answer. It has 30 seconds in all, and its fetch may take 15.
    public static let patience: TimeInterval = 2

    static let at = "at"
    static let asked = "asked"
    static let refused = "refused"

    /// The app's CallHandle, which the extension has not got. A test holds the two to one form.
    static func handle(accountId: Int, chatId: Int) -> String {
        "dc:\(accountId):\(chatId)"
    }

    // MARK: - the kept call

    public static var kept: [String: Any]? {
        UserDefaults.shared?.dictionary(forKey: UserDefaults.incomingCallPayloadKey)
    }

    public static func keep(_ payload: [String: Any], now: Date = Date()) {
        var payload = payload
        payload[at] = now.timeIntervalSince1970
        UserDefaults.shared?.set(payload, forKey: UserDefaults.incomingCallPayloadKey)
    }

    /// Hands the kept call out once: nil when there is none, or when nobody rings any more.
    public static func take(now: Date = Date()) -> [String: Any]? {
        guard let payload = kept else { return nil }
        UserDefaults.shared?.set(nil, forKey: UserDefaults.incomingCallPayloadKey)
        return isLive(payload, now: now) ? payload : nil
    }

    public static func forget(msgId: Int, accountId: Int) {
        guard let kept, isCall(kept, msgId: msgId, accountId: accountId) else { return }
        UserDefaults.shared?.set(nil, forKey: UserDefaults.incomingCallPayloadKey)
    }

    /// Whether this very call is still kept: the app may have taken it since.
    public static func isKept(_ payload: [String: Any]) -> Bool {
        guard let kept, let msgId = payload["message_id"] as? Int, let accountId = payload["account_id"] as? Int else { return false }
        return isCall(kept, msgId: msgId, accountId: accountId)
    }

    static func isCall(_ payload: [String: Any], msgId: Int, accountId: Int) -> Bool {
        payload["message_id"] as? Int == msgId && payload["account_id"] as? Int == accountId
    }

    static func isLive(_ payload: [String: Any], now: Date) -> Bool {
        guard let at = payload[at] as? TimeInterval else { return false }
        return abs(now.timeIntervalSince1970 - at) < ringing // abs: a clock set back must not keep it for ever
    }

    // MARK: - a call that is over

    static let overKey = "incomingCallOver"

    /// The extension saw the call end, or taken on another device: it is kept no longer. An app that is awake
    /// with its network down may ring it still: the extension tells it (DarwinNotification.callOver), and it
    /// reads here which call.
    public static func over(msgId: Int, accountId: Int, accepted: Bool, now: Date = Date()) {
        forget(msgId: msgId, accountId: accountId)
        let over: [String: Any] = ["message_id": msgId, "account_id": accountId, "accepted": accepted, at: now.timeIntervalSince1970]
        UserDefaults.shared?.set(over, forKey: overKey)
    }

    /// The call the extension last saw end, for a minute: an app that slept through the telling hears it late.
    public static func lastOver(now: Date = Date()) -> (msgId: Int, accountId: Int, accepted: Bool)? {
        guard let over = UserDefaults.shared?.dictionary(forKey: overKey),
              let at = over[at] as? TimeInterval, abs(now.timeIntervalSince1970 - at) < 60,
              let msgId = over["message_id"] as? Int, let accountId = over["account_id"] as? Int else { return nil }
        return (msgId, accountId, over["accepted"] as? Bool == true)
    }

    // MARK: - the extension's side

    /// The kept call that CallKit is asked about next, marked so: an app that is awake leaves it alone meanwhile.
    /// The extension calls this while it still says that it fetches, so the app has not looked yet.
    /// A call CallKit refused is the app's: asked about again at the next push, its notice would come twice.
    public static func toAsk(now: Date = Date()) -> [String: Any]? {
        guard var kept, kept[refused] == nil, isLive(kept, now: now) else { return nil }
        kept[asked] = now.timeIntervalSince1970
        UserDefaults.shared?.set(kept, forKey: UserDefaults.incomingCallPayloadKey)
        return kept
    }

    public enum Answer: Equatable {
        case taken
        case refused(String)
        case appHasIt // the app took the call before CallKit was asked
    }

    /// Asks CallKit to take the call, and keeps it when CallKit does not. `report` is CXProvider's
    /// reportNewIncomingVoIPPushPayload; one that never answers counts as a refusal.
    public static func ask(_ payload: [String: Any], patience: TimeInterval = patience, report: ([String: Any], @escaping (Error?) -> Void) -> Void) async -> Answer {
        guard isKept(payload) else { return .appHasIt }
        mark(payload, asked, Date().timeIntervalSince1970)
        let answer: Answer = await withCheckedContinuation { continuation in
            let once = Once(continuation)
            report(payload) { error in
                once.resume(error.map { .refused($0.localizedDescription) } ?? .taken)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + patience) {
                once.resume(.refused("no answer in \(patience) s"))
            }
        }
        if answer == .taken, let msgId = payload["message_id"] as? Int, let accountId = payload["account_id"] as? Int {
            forget(msgId: msgId, accountId: accountId)
        } else {
            mark(payload, refused, true)
        }
        return answer
    }

    /// Only on the call itself: the app may have taken it in the meantime, and then it is not kept again.
    private static func mark(_ payload: [String: Any], _ key: String, _ value: Any) {
        guard isKept(payload), var kept else { return }
        kept[key] = value
        UserDefaults.shared?.set(kept, forKey: UserDefaults.incomingCallPayloadKey)
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Answer, Never>?

        init(_ continuation: CheckedContinuation<Answer, Never>) {
            self.continuation = continuation
        }

        func resume(_ answer: Answer) {
            lock.lock()
            defer { lock.unlock() }
            continuation?.resume(returning: answer)
            continuation = nil
        }
    }

    // MARK: - the app's side

    /// Whether a push that has woken the app starts the extension too: one that shows something, and may be
    /// changed first. Its message is the extension's to fetch then, and the app only rings what that keeps.
    /// The relay's other push, which shows nothing, wakes the app alone.
    public static func startsTheExtension(_ push: [AnyHashable: Any]) -> Bool {
        guard let aps = push["aps"] as? [String: Any] else { return false }
        return aps["alert"] != nil && (aps["mutable-content"] as? NSNumber)?.boolValue == true
    }

    public enum Look: Equatable {
        case none, wait, ring
    }

    /// What an app that a push has woken does with the kept call. While the extension still has it, it waits:
    /// CallKit may take the call yet. One whose extension died is rung as well.
    public static func look(_ kept: [String: Any]?, extensionRuns: Bool, now: Date = Date()) -> Look {
        guard let kept, isLive(kept, now: now) else { return extensionRuns ? .wait : .none }
        if kept[refused] != nil { return .ring }
        if extensionRuns { return .wait }
        if let asked = kept[asked] as? TimeInterval, abs(now.timeIntervalSince1970 - asked) < patience + 1 { return .wait }
        return .ring
    }

    public enum Tap: Equatable {
        case answer, ringAndAnswer, nothing
    }

    /// What a tap on a call's notice does. `ringing` is the call the app has in hand.
    public static func tapped(msgId: Int, accountId: Int, ringing: (msgId: Int?, accountId: Int)?, kept: [String: Any]?, now: Date = Date()) -> Tap {
        if let ringing, ringing.msgId == msgId, ringing.accountId == accountId { return .answer }
        if let kept, isCall(kept, msgId: msgId, accountId: accountId), isLive(kept, now: now) { return .ringAndAnswer }
        return .nothing
    }
}

public extension UNNotificationContent {
    /// The notice of one call, whoever put it there.
    func isCallNotice(msgId: Int, accountId: Int) -> Bool {
        userInfo["answer_call"] != nil && CallHandOver.isCall(userInfo as? [String: Any] ?? [:], msgId: msgId, accountId: accountId)
    }
}

public extension UNMutableNotificationContent {
    /// The notice as iOS shows a call from a person: the caller's initials and the ringtone. It is no louder than
    /// a call: in a Focus CallKit is silent, and so is this.
    func asCall(hasVideo: Bool) -> UNNotificationContent {
        sound = .defaultRingtone
        guard let accountId = userInfo["account_id"] as? Int, let chatId = userInfo["chat_id"] as? Int else { return self }
        let handle = CallHandOver.handle(accountId: accountId, chatId: chatId)
        let caller = INPerson(personHandle: INPersonHandle(value: handle, type: .unknown),
                              nameComponents: nil,
                              displayName: title,
                              image: nil,
                              contactIdentifier: nil,
                              customIdentifier: handle)
        let intent = INStartCallIntent(callRecordFilter: nil,
                                       callRecordToCallBack: nil,
                                       audioRoute: .unknown,
                                       destinationType: .normal,
                                       contacts: [caller],
                                       callCapability: hasVideo ? .videoCall : .audioCall)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        // as StartCallIntentHandler.donate has them: deleting the chat or the profile deletes this too
        interaction.identifier = "\(accountId).\(chatId)"
        interaction.groupIdentifier = "\(accountId)"
        interaction.donate(completion: nil)
        do {
            return try updating(from: intent)
        } catch {
            UserDefaults.pushToDebugArray("ERR☎️NOTICE " + error.localizedDescription)
            return self
        }
    }
}
