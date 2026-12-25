import UserNotifications
import CallKit
import DcCore

/// If one profile is stuck on connecting then all notifications are delayed by this amount of seconds
/// so this is a tradeoff between how long we want to try to gather notifications and how long we want to let the user wait
/// in case they have a broken profile.
let fetchTimeout = 15.0

class NotificationService: UNNotificationServiceExtension {
    let dcAccounts = DcAccounts.shared
    let unc = UNUserNotificationCenter.current()
    let notificationManager = NotificationManager(dcAccounts: DcAccounts.shared)

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        Task {
            await didReceive(request, withContentHandler: contentHandler)
        }
    }

    func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) async {
        let nowTimestamp = Date().timeIntervalSince1970
        UserDefaults.pushToDebugArray("🤜")

        let dnc = DarwinNotificationCenter.current
        if await dnc.didReply(.appRunningConfirmation, to: .appRunningQuestion, timeout: .now() + .seconds(2)) {
            UserDefaults.pushToDebugArray("ABORT4_AS_MAIN_RUNS")
            contentHandler(silentNotification(for: request))
            return
        }
        if UserDefaults.nseFetching {
            UserDefaults.pushToDebugArray("ABORT5_AS_NSE_RUNS")
            contentHandler(silentNotification(for: request))
            return
        }
        UserDefaults.setNseFetching(for: fetchTimeout)

        dcAccounts.openDatabase(writeable: false)
        let eventEmitter = dcAccounts.getEventEmitter()

        // Queue the bestAttempt notification in case the NSE is killed due to memory usage
        try? await unc.add(UNNotificationRequest(
            identifier: "best_attempt",
            content: request.content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: fetchTimeout + 1, repeats: false)
        ))

        // Log to debug array when memory is low
        let memoryPressureSource = DispatchSource.makeMemoryPressureSource(eventMask: .critical)
        memoryPressureSource.setEventHandler { [weak memoryPressureSource] in
            guard let memoryPressureSource, !memoryPressureSource.isCancelled else { return }
            memoryPressureSource.cancel()
            UserDefaults.pushToDebugArray("ERR5_LOW_MEM")
        }
        memoryPressureSource.activate()

        let eventEmitterTask = Task {
            while true {
                guard let event = eventEmitter.getNextEvent() else { break }
                if event.id == DC_EVENT_ACCOUNTS_BACKGROUND_FETCH_DONE { break }
                switch event.id {
                #if DEBUG
                case DC_EVENT_ERROR:
                    print("❤️ [\(event.accountId)] \(event.data2String)")
                case DC_EVENT_WARNING:
                    print("🧡 [\(event.accountId)] \(event.data2String)")
                case DC_EVENT_INFO:
                    print("💙 [\(event.accountId)] \(event.data2String)")
                #endif
                case DC_EVENT_INCOMING_MSG:
                    await notificationManager.notifyIncomingMessage(event.data2Int, chatId: event.data1Int, accountId: event.accountId)
                case DC_EVENT_INCOMING_REACTION:
                    await notificationManager.notifyIncomingReaction(event.data2String, from: event.data1Int, msgId: event.data2Int, accountId: event.accountId)
                case DC_EVENT_INCOMING_WEBXDC_NOTIFY:
                    await notificationManager.notifyIncomingWebxdcNotify(event.data2String, msgId: event.data2Int, accountId: event.accountId)
                case DC_EVENT_INCOMING_CALL:
                    UserDefaults.pushToDebugArray("☎️")
                    let payload: [String: Any] = [
                        "event_id": Int(DC_EVENT_INCOMING_CALL),
                        "account_id": event.accountId,
                        "message_id": event.data1Int,
                        "place_call_info": event.data2String,
                        "has_video": event.data2Int == 1,
                    ]
                    CallHandOver.keep(payload)
                    if !canUseCallKit {
                        let dcContext = dcAccounts.get(id: event.accountId)
                        let msg = dcContext.getMessage(id: event.data1Int)
                        let chat = dcContext.getChat(chatId: msg.chatId)
                        if let content = UNMutableNotificationContent(forIncomingCallMsg: msg, hasVideo: event.data2Int == 1, chat: chat, context: dcContext) {
                            try? await unc.add(UNNotificationRequest(identifier: content.idOrRandomUUID(), content: content, trigger: nil))
                        }
                    } else {
                        // If a call comes in we want to stop fetching in the
                        // NSE soon and transfer to the main app.
                        // We wait one second in case we instantly get a call ended event
                        // which might happen if this is the first NSE run after no network.
                        Task {
                            try? await Task.sleep(nanoseconds: 1_000_000_000)
                            if UserDefaults.shared?.value(forKey: UserDefaults.incomingCallPayloadKey) != nil {
                                dcAccounts.stopBackgroundFetch()
                            }
                        }
                    }
                case DC_EVENT_CALL_ENDED:
                    await notificationManager.notifyIncomingMessage(event.data1Int, accountId: event.accountId)
                    fallthrough
                case DC_EVENT_INCOMING_CALL_ACCEPTED:
                    UserDefaults.pushToDebugArray(event.id == DC_EVENT_CALL_ENDED ? "☎️ENDED" : "☎️ACCEPTED")
                    // fm: only this call: a newer one may be kept by now, and an app that rings this one is told
                    CallHandOver.over(msgId: event.data1Int, accountId: event.accountId, accepted: event.id == DC_EVENT_INCOMING_CALL_ACCEPTED)
                    DarwinNotificationCenter.current.post(.callOver)
                    NotificationManager.removeCallNotices(event.data1Int, accountId: event.accountId)
                case DC_EVENT_MSGS_NOTICED:
                    NotificationManager.removeNotificationsForChat(event.data1Int, accountId: event.accountId)
                case DC_EVENT_MSGS_CHANGED:
                    guard event.data2Int > 0 else { break }
                    await notificationManager.updateNotification(forMsg: event.data2Int, accountId: event.accountId)
                case DC_EVENT_MSG_READ, DC_EVENT_MSG_DELETED:
                    NotificationManager.removeNotificationsForMessage(event.data2Int, accountId: event.accountId)
                default: break
                }
            }
        }

        if dcAccounts.backgroundFetch(timeout: UInt64(fetchTimeout)) {
            unc.removePendingNotificationRequests(withIdentifiers: ["best_attempt"])
            unc.removeDeliveredNotifications(withIdentifiers: ["best_attempt"])
            NotificationManager.removeBarePushes() // fm: those of the pushes before this one
            UserDefaults.pushToDebugArray(String(format: "OK2 %.3fs", Date().timeIntervalSince1970 - nowTimestamp))
        } else {
            UserDefaults.pushToDebugArray("ERR3_CORE")
        }

        // Wait for DC_EVENT_ACCOUNTS_BACKGROUND_FETCH_DONE to be processed
        await eventEmitterTask.value

        let call = canUseCallKit ? CallHandOver.toAsk() : nil // fm: before the app hears that we are done
        UserDefaults.setNseFetchingDone()

        // This silent notification updates the badge number
        let silentNotification = silentNotification(for: request)
        silentNotification.badge = dcAccounts.getFreshMessagesCount() as NSNumber
        let notice = call.flatMap(callNotice(for:)) // made while the database is open
        notice?.badge = silentNotification.badge
        dcAccounts.closeDatabase()
        UserDefaults.shared?.set(true, forKey: UserDefaults.hasExtensionAttemptedToSend) // force UI updates in case app was suspended

        if let call {
            // reportNewIncomingVoIPPushPayload ends up in didReceiveIncomingPushWith in the main app
            switch await CallHandOver.ask(call, report: { CXProvider.reportNewIncomingVoIPPushPayload($0, completion: $1) }) {
            case .taken:
                UserDefaults.pushToDebugArray("OK☎️")
            case .appHasIt:
                UserDefaults.pushToDebugArray("☎️APP_HAS_IT")
            case .refused(let why):
                UserDefaults.pushToDebugArray("ERR☎️ " + why)
                if let notice, CallHandOver.isKept(call) {
                    // fm: the push itself becomes the call's notice, and a tap on it answers
                    UserDefaults.pushToDebugArray("☎️NOTICE")
                    contentHandler(notice.asCall(hasVideo: call["has_video"] as? Bool == true))
                    return
                }
            }
        }

        contentHandler(silentNotification)
    }

    override func serviceExtensionTimeWillExpire() {
        // Called just before the extension will be terminated by the system.
        // Use this as an opportunity to deliver your "best attempt" at modified content, otherwise the original push payload will be used.

        // For Delta Chat, it is just fine to do nothing - assume eg. bad network or mail servers not reachable,
        // then a "You have new messages" is the best that can be done.
        UserDefaults.pushToDebugArray("ERR4_TIME")
        UserDefaults.setNseFetchingDone()
    }

    private func callNotice(for call: [String: Any]) -> UNMutableNotificationContent? {
        guard let accountId = call["account_id"] as? Int, let msgId = call["message_id"] as? Int else { return nil }
        let dcContext = dcAccounts.get(id: accountId)
        let msg = dcContext.getMessage(id: msgId)
        let chat = dcContext.getChat(chatId: msg.chatId)
        return UNMutableNotificationContent(forIncomingCallMsg: msg, hasVideo: call["has_video"] as? Bool == true, chat: chat, context: dcContext, callKitRefused: true)
    }

    /// To show nothing at all, answer with an empty `UNMutableNotificationContent()`; that requires the
    /// `com.apple.developer.usernotifications.filtering` entitlement, which Apple grants on request.
    /// fm: we have not got it, and without it iOS shows the push's own words for an empty answer, with a
    /// banner and a sound. So they come in as quietly as they can: no sound, and the screen stays dark.
    /// The app, or the next run of this extension, takes them out of the notification centre.
    private func silentNotification(for request: UNNotificationRequest) -> UNMutableNotificationContent {
        let content = request.content.mutableCopy() as? UNMutableNotificationContent ?? UNMutableNotificationContent()
        content.sound = nil
        content.interruptionLevel = .passive
        return content
    }
}
