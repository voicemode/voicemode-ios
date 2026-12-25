import AVFoundation
import CallKit
import UserNotifications
import DcCore
import WebRTC

enum CallDirection {
    case incoming
    case outgoing
}

class DcCall {
    let contextId: Int
    let chatId: Int
    let uuid: UUID
    let direction: CallDirection
    let hasVideoInitially: Bool
    var messageId: Int?        // set for incoming calls or after dc_place_outgoing_call()
    var placeCallInfo: String? // payload from caller given to dc_place_outgoing_call()
    var callAcceptedHere: Bool // for multidevice, stop ringing elsewhere
    @Published fileprivate(set) var isMuted = false // the call screen follows this
    fileprivate var ownMutes: Set<UUID> = [] // actions of setMuted the system has not brought back
    fileprivate var newestOwnMute: UUID?
    // both on main, for an incoming call
    fileprivate var systemTookIt: Bool? // nil: CallKit has not answered yet
    fileprivate var answerOnceReported = false

    init(contextId: Int, chatId: Int, uuid: UUID, direction: CallDirection, hasVideoInitially: Bool, messageId: Int? = nil, placeCallInfo: String? = nil) {
        self.contextId = contextId
        self.chatId = chatId
        self.uuid = uuid
        self.direction = direction
        self.hasVideoInitially = hasVideoInitially
        self.messageId = messageId
        self.placeCallInfo = placeCallInfo
        self.callAcceptedHere = false
    }
}

extension CXCallUpdate {
    /// Holding, grouping and tones each ask the app for an action, and we answer
    /// none of them. A flag left unset is the system's default, not false.
    func refuseWhatWeDoNotAnswer() {
        supportsHolding = false
        supportsGrouping = false
        supportsUngrouping = false
        supportsDTMF = false
    }
}

/// Tells the system how an outgoing call goes. The system waits for an answer
/// to the start it was asked for: with none it gives the call up by itself and
/// says "Call Failed", while the call goes on.
final class OutgoingCallReporter {
    private var started: UUID? // the call we said has started, until we say it connected

    /// Answers the system's start: yes for `current`, the call being placed.
    func start(_ action: CXStartCallAction, current: UUID?, provider: CXProvider) {
        guard current == action.callUUID else {
            logger.warning("☎️ asked to start a call that is not the current one")
            return action.fail()
        }
        started = action.callUUID
        action.fulfill()
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
    }

    /// The other side took the call, so the car and the lock screen can show a
    /// call and not "calling". A self-ring is an incoming call to the system:
    /// it was never started here, and nothing is said of it.
    func connected(_ uuid: UUID, provider: CXProvider?) {
        guard started == uuid else { return }
        started = nil
        provider?.reportOutgoingCall(with: uuid, connectedAt: nil)
    }
}

extension DcCall {
    /// Whether the system ends the call: its end action lets the call go and tells the caller. A call it
    /// refused, as in a Focus, it does not know: it answers the end action with an error, and nobody lets the
    /// call go. Such a call the app ends as it does where there is no CallKit.
    static func systemEnds(usesCallKit: Bool, systemRefusedIt: Bool) -> Bool {
        usesCallKit && !systemRefusedIt
    }
}

/// One mute for the call, whoever presses it: the call screen's button or the
/// system's own (the lock screen, the car, a headset).
extension DcCall {
    /// The call screen's button. The microphone goes at once and the system is
    /// told after: a system that refuses must not keep the microphone open.
    func setMuted(_ muted: Bool, tell controller: CXCallController?) {
        isMuted = muted
        guard let controller else { return }
        let action = CXSetMutedCallAction(call: uuid, muted: muted)
        ownMutes.insert(action.uuid)
        newestOwnMute = action.uuid
        controller.request(CXTransaction(action: action)) { error in
            guard let error else { return }
            logger.error("☎️ the system did not take the mute: \(error.localizedDescription)")
            OneButton.shared.log("mute \(muted) not taken by the system: \(error)")
        }
    }

    /// Answers the system's mute. The button's own come back here too, late: an
    /// old one must not open the microphone again. The newest is taken, since a
    /// press in the car may have come back between, and it was before ours.
    static func answer(_ action: CXSetMutedCallAction, current: DcCall?) {
        guard let current, current.uuid == action.callUUID else {
            logger.warning("☎️ asked to mute a call that is not the current one")
            return action.fail()
        }
        let ours = current.ownMutes.remove(action.uuid) != nil
        if !ours || action.uuid == current.newestOwnMute {
            current.isMuted = action.isMuted
        }
        action.fulfill()
    }
}

class CallManager: NSObject {
    static let shared = CallManager()

    private let voIPPushManager: VoIPPushManager
    private let provider: CXProvider?
    private let callController: CXCallController?
    private let callObserver: CXCallObserver?
    private var currentCall: DcCall?
    private var selfRingUuid: UUID? // a one-button ring not yet answered
    private let outgoingReporter = OutgoingCallReporter()

    override init() {
        voIPPushManager = VoIPPushManager()
        if canUseCallKit {
            let configuration = CXProviderConfiguration()
            configuration.supportsVideo = true
            configuration.maximumCallsPerCallGroup = 1
            configuration.supportedHandleTypes = [.generic]
            provider = CXProvider(configuration: configuration)
            callController = CXCallController()
            callObserver = CXCallObserver()
        } else {
            provider = nil
            callController = nil
            callObserver = nil
        }

        super.init()

        provider?.setDelegate(self, queue: nil)
        callObserver?.setDelegate(self, queue: nil)

        NotificationCenter.default.addObserver(self, selector: #selector(CallManager.handleIncomingCallEvent(_:)), name: Event.incomingCall, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(CallManager.handleIncomingCallAcceptedEvent(_:)), name: Event.incomingCallAccepted, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(CallManager.handleCallEndedEvent(_:)), name: Event.callEnded, object: nil)
    }

    func placeOutgoingCall(dcContext: DcContext, dcChat: DcChat, hasVideoInitially: Bool) {
        // fm: a call from the car, Recents or Siri comes with the phone locked too. Nothing brings the app to the
        // front then, and with its network closed the call would ring here while its invite waits on the phone.
        if UIApplication.shared.applicationState == .background || !UserDefaults.mainIoRunning {
            startIoForACall()
            // the log says whether a dial from the car came here, and the seconds iOS gave it
            UserDefaults.pushToDebugArray("☎️PLACED \(Int(min(999, UIApplication.shared.backgroundTimeRemaining)))s")
        }
        // iOS asks for the microphone once. Left to the call's sound, it asks
        // over a call that already rings; in the background it can't ask.
        let session = AVAudioSession.sharedInstance()
        if session.recordPermission == .undetermined, UIApplication.shared.applicationState != .background {
            return session.requestRecordPermission { _ in
                DispatchQueue.main.async { [self] in
                    place(dcContext: dcContext, dcChat: dcChat, hasVideoInitially: hasVideoInitially)
                }
            }
        }
        place(dcContext: dcContext, dcChat: dcChat, hasVideoInitially: hasVideoInitially)
    }

    private func place(dcContext: DcContext, dcChat: DcChat, hasVideoInitially: Bool) {
        guard !isCalling() else {
            return logger.warning("already calling")
        }

        let uuid = UUID()
        currentCall = DcCall(contextId: dcContext.id, chatId: dcChat.id, uuid: uuid, direction: .outgoing, hasVideoInitially: hasVideoInitially)

        if canUseCallKit {
            let nameToDisplay = dcChat.name
            let handle = CXHandle(type: .generic, value: CallHandle.encode(accountId: dcContext.id, chatId: dcChat.id))
            let startCallAction = CXStartCallAction(call: uuid, handle: handle)
            startCallAction.isVideo = hasVideoInitially

            let transaction = CXTransaction(action: startCallAction)
            callController?.request(transaction) { [weak self, currentCall] error in
                if let error {
                    logger.error("☎️ failed to start call: \(error.localizedDescription)")
                    OneButton.shared.log("start call failed: \(error)")
                } else if let currentCall {
                    logger.info("☎️ call started to \(nameToDisplay)")
                    // the handle names the chat by id; Recents shows this name
                    let update = CXCallUpdate()
                    update.remoteHandle = handle
                    update.localizedCallerName = nameToDisplay
                    update.hasVideo = hasVideoInitially
                    update.refuseWhatWeDoNotAnswer()
                    self?.provider?.reportCall(with: uuid, updated: update)
                    StartCallIntentHandler.donate(call: currentCall)
                    AudioController.stopBackgroundPlayback()
                    DispatchQueue.main.async {
                        CallWindow.shared?.showCallUI(for: currentCall)
                    }
                }
            }
        } else if let currentCall {
            StartCallIntentHandler.donate(call: currentCall)
            AudioController.stopBackgroundPlayback()
            DispatchQueue.main.async {
                CallWindow.shared?.showCallUI(for: currentCall)
            }
        }
    }

    @objc private func handleIncomingCallEvent(_ notification: Notification) {
        guard let ui = notification.userInfo else { return }
        guard let accountId = ui["account_id"] as? Int,
              let msgId = ui["message_id"] as? Int,
              let placeCallInfo = ui["place_call_info"] as? String else { return }
        let hasVideo = ui["has_video"] as? Bool == true
        if !canUseCallKit {
            let dcContext = DcAccounts.shared.get(id: accountId)
            let dcMsg = dcContext.getMessage(id: msgId)
            let dcChat = dcContext.getChat(chatId: dcMsg.chatId)
            if let content = UNMutableNotificationContent(forIncomingCallMsg: dcMsg, hasVideo: hasVideo, chat: dcChat, context: dcContext) {
                let request = UNNotificationRequest(identifier: "incoming-call", content: content, trigger: nil)
                UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
            }
        }
        // the observer hears of a call a moment late: the same one may come again before, kept by the extension
        guard !isCalling(), !isCurrent(msgId: msgId, accountId: accountId) else { return }
        CallHandOver.forget(msgId: msgId, accountId: accountId)
        reportIncomingCall(accountId: accountId, msgId: msgId, placeCallInfo: placeCallInfo, hasVideo: hasVideo)
        DispatchQueue.main.async { [self] in
            if UIApplication.shared.applicationState == .background { startIoForACall() }
        }
    }

    /// On main: when the network was last started for a call (`startIoForACall`).
    private(set) var ioStartedForACallAt: Date?

    /// fm: the extension saw this call end, or taken on another device, while our network was down. If we ring
    /// it still, it ends here as it would have by our own network.
    func over(msgId: Int, accountId: Int, accepted: Bool) {
        guard isCurrent(msgId: msgId, accountId: accountId), currentCall?.direction == .incoming, currentCall?.callAcceptedHere != true else { return }
        UserDefaults.pushToDebugArray("☎️OVER")
        NotificationCenter.default.post(name: accepted ? Event.incomingCallAccepted : Event.callEnded, object: nil, userInfo: ["account_id": accountId, "message_id": msgId])
    }

    private func isCurrent(msgId: Int, accountId: Int) -> Bool {
        currentCall?.messageId == msgId && currentCall?.contextId == accountId
    }

    /// didBecomeActive or willEnterForeground are not called when a call starts the app or wakes it,
    /// so we need to start IO here: for a call that comes, for one answered and for one placed.
    func startIoForACall() {
        ioStartedForACallAt = Date()
        UserDefaults.setMainIoRunning()
        DcAccounts.shared.startIo()
        DcAccounts.shared.maybeNetwork()
        let appDelegate = UIApplication.shared.delegate as? AppDelegate
        appDelegate?.registerBackgroundTask()
    }

    // this function is called from didReceiveIncomingPushWith
    // and needs to report an incoming call _immediately_ and _unconditionally_.
    // dispatching and conditions should be done by the caller
    func reportIncomingCall(accountId: Int, msgId: Int, placeCallInfo: String, hasVideo: Bool, thenAnswer: Bool = false) {
        let dcContext = DcAccounts.shared.get(id: accountId)
        let dcMsg = dcContext.getMessage(id: msgId)
        let dcChat = dcContext.getChat(chatId: dcMsg.chatId)
        let name = dcChat.name
        // one call, one name: told of it twice, the system must not show two
        let known = isCurrent(msgId: msgId, accountId: accountId) ? currentCall : nil
        let call = known ?? DcCall(contextId: accountId, chatId: dcChat.id, uuid: UUID(), direction: .incoming, hasVideoInitially: hasVideo, messageId: msgId, placeCallInfo: placeCallInfo)
        let uuid = call.uuid
        currentCall = call
        if thenAnswer { call.answerOnceReported = true }

        if canUseCallKit {
            let update = CXCallUpdate()
            update.remoteHandle = CXHandle(type: .generic, value: CallHandle.encode(accountId: accountId, chatId: dcChat.id))
            update.localizedCallerName = name
            update.refuseWhatWeDoNotAnswer()
            update.hasVideo = hasVideo

            provider?.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
                if let error {
                    logger.info("☎️ failed to report incoming call: \(error.localizedDescription)")
                }
                // a call the system knows already is refused the second time, and rings on
                guard known == nil else { return }
                UserDefaults.pushToDebugArray(error.map { "ERR☎️APP " + $0.localizedDescription } ?? "☎️RINGS")
                DispatchQueue.main.async { self?.reported(call, taken: error == nil) }
            }
        } else if thenAnswer {
            answerIncomingCall()
        }
        AudioController.stopBackgroundPlayback()
    }

    private func reported(_ call: DcCall, taken: Bool) {
        call.systemTookIt = taken
        if call.answerOnceReported { answer(call) }
        guard taken, let msgId = call.messageId else { return }
        // the extension's notice may come a moment after the app has the call
        for later in [0.0, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + later) {
                NotificationManager.removeCallNotices(msgId, accountId: call.contextId)
            }
        }
    }

    /// Answers an incoming call for the person who tapped its notice: through the system once it rings there, and
    /// without it where it will not ring, as in a Focus. That is what a tap on the call's message in its chat does.
    private func answer(_ call: DcCall) {
        guard currentCall === call else { return }
        guard canUseCallKit, call.systemTookIt != false else { return answerIncomingCall() }
        guard call.systemTookIt == true else {
            call.answerOnceReported = true
            return
        }
        call.answerOnceReported = false
        callController?.request(CXTransaction(action: CXAnswerCallAction(call: call.uuid))) { error in
            guard let error else { return }
            logger.error("☎️ the system did not take the answer: \(error.localizedDescription)")
        }
    }

    /// fm: a tap on a call's notice, which stands where CallKit would not take the call from the extension.
    /// The app may ring it already, since it starts with the call it finds kept; or the tap is first.
    func answerFromNotice(msgId: Int, accountId: Int) {
        let ringing = currentCall.map { (msgId: $0.messageId, accountId: $0.contextId) }
        let tap = CallHandOver.tapped(msgId: msgId, accountId: accountId, ringing: ringing, kept: CallHandOver.kept)
        logger.info("☎️ notice tapped: \(tap)")
        NotificationManager.removeCallNotices(msgId, accountId: accountId)
        switch tap {
        case .answer:
            currentCall.map(answer)
        case .ringAndAnswer:
            guard !isCalling(), let call = CallHandOver.take(), let placeCallInfo = call["place_call_info"] as? String else { return }
            reportIncomingCall(accountId: accountId, msgId: msgId, placeCallInfo: placeCallInfo, hasVideo: call["has_video"] as? Bool == true, thenAnswer: true)
        case .nothing:
            break
        }
    }

    @objc private func handleIncomingCallAcceptedEvent(_ notification: Notification) {
        guard let ui = notification.userInfo,
              let accountId = ui["account_id"] as? Int,
              let msgId = ui["message_id"] as? Int else { return }
        forgetKept(msgId: msgId, accountId: accountId)

        if let currentCall, currentCall.contextId == accountId, currentCall.messageId == msgId {
            if !currentCall.callAcceptedHere {
                logger.info("☎️ incoming call accepted on other device")
                let uuid = currentCall.uuid
                self.currentCall = nil  // avoid dcContext.endCall() being called
                endCallController(uuid: uuid)
            }

            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [
                "incoming-call"
            ])
        }
    }

    private func forgetKept(msgId: Int, accountId: Int) {
        CallHandOver.forget(msgId: msgId, accountId: accountId)
        NotificationManager.removeCallNotices(msgId, accountId: accountId)
    }

    @objc private func handleCallEndedEvent(_ notification: Notification) {
        guard let ui = notification.userInfo else { return }
        guard let accountId = ui["account_id"] as? Int,
              let msgId = ui["message_id"] as? Int else { return }
        forgetKept(msgId: msgId, accountId: accountId)
        if let currentCall, currentCall.contextId == accountId, currentCall.messageId == msgId {
            logger.info("☎️ call to end (\(accountId),\(msgId)) is the current call :)")
            endCallController(uuid: currentCall.uuid)
        } else {
            logger.info("☎️ call (\(accountId),\(msgId)) already ended")
        }

        if currentCall == nil || (currentCall?.contextId == accountId && currentCall?.messageId == msgId) {
            DispatchQueue.main.async {
                CallWindow.shared?.quitCallUI()
            }
        }

        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [
            "incoming-call"
        ])
    }

    func endCallControllerAndHideUI() {
        guard let currentCall else { return }

        endCallController(uuid: currentCall.uuid)

        DispatchQueue.main.async {
            CallWindow.shared?.quitCallUI()
        }
    }

    private func endCallController(uuid: UUID) {
        let refused = currentCall?.uuid == uuid && currentCall?.systemTookIt == false
        if DcCall.systemEnds(usesCallKit: canUseCallKit, systemRefusedIt: refused) {
            let endCallAction = CXEndCallAction(call: uuid)
            let transaction = CXTransaction(action: endCallAction)

            // requesting CXEndCallAction will result in provider(CXEndCallAction) being called below, which results in dcContext.endCall() for valid objects
            callController?.request(transaction) { error in
                if let error {
                    logger.info("☎️ error ending call: \(error.localizedDescription)")
                } else {
                    logger.info("☎️ call ended successfully")
                }
            }
        } else if let currentCall, let messageId = currentCall.messageId {
            let dcContext = DcAccounts.shared.get(id: currentCall.contextId)
            self.currentCall = nil
            dcContext.endCall(msgId: messageId)
        }
    }

    /// One-button, with VoiceMode in the background or the phone locked: iOS
    /// refuses a background app's CXStartCallAction (6) but lets it report
    /// an incoming call. So this phone rings with the chat's name, and
    /// answering it (the headset button) places the real outgoing call:
    /// answerIncomingCall shows the call UI for this outgoing DcCall.
    func ringSelf(dcContext: DcContext, dcChat: DcChat, completion: @escaping (Error?) -> Void) {
        guard canUseCallKit, let provider else {
            return completion(CXErrorCodeIncomingCallError(.unknown))
        }
        let uuid = UUID()
        currentCall = DcCall(contextId: dcContext.id, chatId: dcChat.id, uuid: uuid, direction: .outgoing, hasVideoInitially: false)
        selfRingUuid = uuid
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: CallHandle.encode(accountId: dcContext.id, chatId: dcChat.id))
        update.localizedCallerName = dcChat.name
        update.refuseWhatWeDoNotAnswer()
        update.hasVideo = false
        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            DispatchQueue.main.async {
                if error != nil, self?.currentCall?.uuid == uuid {
                    self?.currentCall = nil
                    self?.selfRingUuid = nil
                }
                completion(error)
            }
        }
        // unanswered: stop ringing, as a missed call would
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, selfRingUuid == uuid else { return }
            selfRingUuid = nil
            if currentCall?.uuid == uuid {
                currentCall = nil
            }
            provider.reportCall(with: uuid, endedAt: Date(), reason: .unanswered)
            OneButton.shared.log("self-ring unanswered after 30 s: ended")
        }
    }

    func setMuted(_ muted: Bool, for call: DcCall) {
        call.setMuted(muted, tell: callController)
    }

    /// Called on the event loop's thread; the start is answered on main.
    func reportOutgoingCallConnected(uuid: UUID) {
        DispatchQueue.main.async { [self] in
            outgoingReporter.connected(uuid, provider: provider)
        }
    }

    func isCalling() -> Bool {
        if canUseCallKit, let callObserver {
            for call in callObserver.calls {
                if !call.hasEnded {
                    return true
                }
            }
            return false
        } else {
            return currentCall != nil
        }
    }

    func answerIncomingCall(forMessage msgId: Int, chatId: Int, contextId: Int) {
        guard currentCall?.messageId == msgId, currentCall?.chatId == chatId, currentCall?.contextId == contextId else { return }
        answerIncomingCall()
    }
    func answerIncomingCall() {
        guard let currentCall else { return }
        StartCallIntentHandler.donate(call: currentCall)
        CallWindow.shared?.showCallUI(for: currentCall)
    }
}

extension CallManager: CXProviderDelegate {
    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        logger.info("☎️ call start asked for")
        outgoingReporter.start(action, current: currentCall?.uuid, provider: provider)
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        logger.info("☎️ call accepted pressed")
        DispatchQueue.main.async {
            if CallManager.shared.selfRingUuid == action.callUUID {
                CallManager.shared.selfRingUuid = nil
                OneButton.shared.log("self-ring answered: placing the call")
            }
            // the app may have closed its network while the call rang on a locked phone (LastSeconds)
            if !UserDefaults.mainIoRunning { CallManager.shared.startIoForACall() }
            CallManager.shared.answerIncomingCall()
            action.fulfill()
        }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        logger.info("☎️ call ended pressed")
        if selfRingUuid == action.callUUID {
            // declined before it was answered: nothing was placed
            selfRingUuid = nil
            if currentCall?.uuid == action.callUUID {
                currentCall = nil
            }
            OneButton.shared.log("self-ring declined")
        }
        if let currentCall, let messageId = currentCall.messageId {
            let dcContext = DcAccounts.shared.get(id: currentCall.contextId)
            self.currentCall = nil
            dcContext.endCall(msgId: messageId)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        let whose = currentCall?.ownMutes.contains(action.uuid) == true ? "our button's" : "the system's"
        logger.info("☎️ mute asked for: \(action.isMuted), \(whose)")
        OneButton.shared.log("mute asked for: \(action.isMuted), \(whose)")
        DcCall.answer(action, current: currentCall)
    }

    /// The system waited for an answer we never gave. It may end the call.
    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        logger.error("☎️ not answered in time: \(type(of: action))")
        OneButton.shared.log("not answered in time: \(type(of: action))")
    }

    func providerDidReset(_ provider: CXProvider) {
        logger.info("☎️ provider did reset")
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        logger.info("☎️ provider did activate audio session")
        RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
    }
}

extension CallManager: CXCallObserverDelegate {
    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        logger.info("☎️ call changed: \(call)")
        OneButton.shared.callChanged(call)
    }
}
