import Foundation
import UserNotifications
import DcCore
import UIKit

public class NotificationManager {

    private let dcAccounts: DcAccounts
    private let inOneSecond = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
    private static let unc = UNUserNotificationCenter.current()

    init(dcAccounts: DcAccounts) {
        self.dcAccounts = dcAccounts
        
        NotificationCenter.default.addObserver(self, selector: #selector(NotificationManager.handleIncomingMessageOnAnyAccount(_:)), name: Event.incomingMessageOnAnyAccount, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(NotificationManager.handleIncomingReaction(_:)), name: Event.incomingReaction, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(NotificationManager.handleIncomingWebxdcNotify(_:)), name: Event.incomingWebxdcNotify, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(NotificationManager.handleMessagesNoticed(_:)), name: Event.messagesNoticed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(NotificationManager.handleMessageDeleted(_:)), name: Event.messageDeleted, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(NotificationManager.handleMessagesChanged(_:)), name: Event.messagesChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(NotificationManager.handleCallEnded(_:)), name: Event.callEnded, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public static func updateBadgeCounters(forceZero: Bool = false) {
        #if MAIN_APPLICATION
        DispatchQueue.main.async {
            let number = forceZero ? 0 : DcAccounts.shared.getFreshMessagesCount()

            // update badge counter on iOS homescreen
            UIApplication.shared.applicationIconBadgeNumber = number

            let appDelegate = UIApplication.shared.delegate as? AppDelegate
            appDelegate?.callWindow.callViewController?.setUnreadMessageCount(number)
        }
        #endif
    }

    public static func notificationEnabledInSystem(completionHandler: @escaping (Bool) -> Void) {
        unc.getNotificationSettings { settings in
            completionHandler(settings.authorizationStatus != .denied)
        }
    }

    public static func removeAllNotifications() {
        unc.removeAllPendingNotificationRequests()
        unc.removeAllDeliveredNotifications()
    }

    public static func removeNotificationsForMessage(_ msgId: Int, accountId: Int) {
        Task {
            await removeNotifications(where: {
                $0.userInfo["account_id"] as? Int == accountId
                    && $0.userInfo["message_id"] as? Int == msgId
            })
            updateBadgeCounters()
        }
    }

    public static func removeNotificationsForChat(_ chatId: Int, accountId: Int) {
        Task {
            await removeNotifications(where: {
                $0.threadIdentifier == "\(accountId)-\(chatId)"
            })
            updateBadgeCounters()
        }
    }

    public static func removeNotificationsForAccount(accountId: Int) {
        Task {
            await removeNotifications(where: {
                $0.userInfo["account_id"] as? Int == accountId
            })
            updateBadgeCounters()
        }
    }

    /// fm: the call was taken, or it is over: its notice would offer to answer it.
    public static func removeCallNotices(_ msgId: Int, accountId: Int) {
        Task { await removeNotifications(where: { $0.isCallNotice(msgId: msgId, accountId: accountId) }) }
    }

    private static func removeNotifications(where filter: (UNNotificationContent) -> Bool) async {
        let pendingNotificationIds = await unc.pendingNotificationRequests()
            .filter { filter($0.content) }
            .map { $0.identifier }
        unc.removePendingNotificationRequests(withIdentifiers: pendingNotificationIds)
        let deliveredNotificationIds = await unc.deliveredNotifications()
            .filter { filter($0.request.content) }
            .map { $0.request.identifier }
        unc.removeDeliveredNotifications(withIdentifiers: deliveredNotificationIds)
    }

    // MARK: - fm: what is worth a banner

    /// A push with nothing of ours in it: the words the relay sends to wake the extension
    /// ("You have new messages"), and no message behind them, so a tap leads nowhere.
    /// The extension hides them, but iOS lets it do so only with Apple's filtering right;
    /// without that right the push shows its own words. Each notification we make for a message names
    /// its account; `best_attempt`, the extension's copy of the push, does not, and is one.
    public static func isBarePush(_ content: UNNotificationContent) -> Bool {
        content.userInfo["account_id"] == nil
    }

    /// Whether a message's notification, made again, would tell the person something new.
    /// iOS shows a banner once more for each notification added again under the same name.
    public static func tellsMore(_ new: UNNotificationContent, than old: UNNotificationContent) -> Bool {
        new.title != old.title || new.body != old.body
    }

    /// How a notification that comes while the app is in front is shown.
    /// `inSight`: the message it names is on the screen. `underACall`: the call's screen covers it.
    static func howToShow(_ content: UNNotificationContent, inSight: Bool, underACall: Bool) -> UNNotificationPresentationOptions {
        // the app is running and makes a banner of its own for each message
        if isBarePush(content) { return [] }
        let isCall = content.userInfo["answer_call"] != nil
        // the person is looking at the message itself: on a call too, once the call's screen is put away
        if inSight && !underACall && !isCall { return [.badge] }
        return [.badge, .banner, .list, .sound]
    }

    /// Takes the bare pushes out of the notification centre.
    public static func removeBarePushes() {
        Task { await removeNotifications(where: isBarePush) }
    }

    // MARK: - Notifications

    @objc private func handleMessagesNoticed(_ notification: Notification) {
        guard let accountId = notification.userInfo?["account_id"] as? Int,
              let chatId = notification.userInfo?["chat_id"] as? Int else { return }

        NotificationManager.removeNotificationsForChat(chatId, accountId: accountId)
    }

    @objc private func handleIncomingMessageOnAnyAccount(_ notification: Notification) {
        NotificationManager.updateBadgeCounters()
        Task {
            guard let accountId = notification.userInfo?["account_id"] as? Int,
                  let chatId = notification.userInfo?["chat_id"] as? Int,
                  let messageId = notification.userInfo?["message_id"] as? Int
            else { return }
            await notifyIncomingMessage(messageId, chatId: chatId, accountId: accountId)
        }
    }

    @objc private func handleCallEnded(_ notification: Notification) {
        Task {
            guard let accountId = notification.userInfo?["account_id"] as? Int,
                  let msgId = notification.userInfo?["message_id"] as? Int else { return }
            await notifyIncomingMessage(msgId, accountId: accountId)
        }
    }

    public func notifyIncomingMessage(_ msgId: Int, chatId: Int? = nil, accountId: Int) async {
        let eventContext = dcAccounts.get(id: accountId)
        let msg = eventContext.getMessage(id: msgId)
        let chat = eventContext.getChat(chatId: chatId ?? msg.chatId)
        if let content = UNMutableNotificationContent(forMessage: msg, chat: chat, context: eventContext) {
            try? await Self.unc.add(UNNotificationRequest(identifier: content.idOrRandomUUID(), content: content, trigger: inOneSecond))
        }
    }

    /// If there is already a notification for this message we update it.
    /// fm: only when it reads differently: a web app that writes a new summary with each update
    /// (the Session View, at every step of an agent) changes its message and says nothing new here.
    public func updateNotification(forMsg msgId: Int, accountId: Int) async {
        let eventContext = dcAccounts.get(id: accountId)
        let msg = eventContext.getMessage(id: msgId)
        let chat = eventContext.getChat(chatId: msg.chatId)
        if let content = UNMutableNotificationContent(forMessage: msg, chat: chat, context: eventContext) {
            let id = content.idOrRandomUUID()
            let pending = await Self.unc.pendingNotificationRequests().first(where: { $0.identifier == id })
            let delivered = await Self.unc.deliveredNotifications().first(where: { $0.request.identifier == id })?.request
            guard let shown = pending ?? delivered, Self.tellsMore(content, than: shown.content) else { return }
            try? await Self.unc.add(UNNotificationRequest(identifier: id, content: content, trigger: pending != nil ? inOneSecond : nil))
        }
    }

    @objc private func handleIncomingReaction(_ notification: Notification) {
        Task {
            guard let accountId = notification.userInfo?["account_id"] as? Int,
                  let msgId = notification.userInfo?["msg_id"] as? Int,
                  let reaction = notification.userInfo?["reaction"] as? String,
                  let contact = notification.userInfo?["contact_id"] as? Int
            else { return }
            await notifyIncomingReaction(reaction, from: contact, msgId: msgId, accountId: accountId)
        }
    }

    public func notifyIncomingReaction(_ reaction: String, from contactId: Int, msgId: Int, accountId: Int) async {
        let eventContext = dcAccounts.get(id: accountId)
        let msg = eventContext.getMessage(id: msgId)
        let chat = eventContext.getChat(chatId: msg.chatId)
        if let content = UNMutableNotificationContent(forReaction: reaction, from: contactId, msg: msg, chat: chat, context: eventContext) {
            try? await Self.unc.add(UNNotificationRequest(identifier: content.idOrRandomUUID(), content: content, trigger: inOneSecond))
        }
    }

    @objc private func handleIncomingWebxdcNotify(_ notification: Notification) {
        Task {
            guard let accountId = notification.userInfo?["account_id"] as? Int,
                  let msgId = notification.userInfo?["msg_id"] as? Int,
                  let text = notification.userInfo?["text"] as? String
            else { return }
            await notifyIncomingWebxdcNotify(text, msgId: msgId, accountId: accountId)
        }
    }

    public func notifyIncomingWebxdcNotify(_ webxdcNotification: String, msgId: Int, accountId: Int) async {
        let eventContext = dcAccounts.get(id: accountId)
        let msg = eventContext.getMessage(id: msgId)
        let chat = eventContext.getChat(chatId: msg.chatId)
        if let content = UNMutableNotificationContent(forWebxdcNotification: webxdcNotification, msg: msg, chat: chat, context: eventContext) {
            try? await Self.unc.add(UNNotificationRequest(identifier: content.idOrRandomUUID(), content: content, trigger: inOneSecond))
        }
    }

    @objc private func handleMessagesChanged(_ notification: Notification) {
        Task {
            guard let accountId = notification.userInfo?["account_id"] as? Int,
                  let msgId = notification.userInfo?["message_id"] as? Int,
                  msgId > 0 else { return }
            await updateNotification(forMsg: msgId, accountId: accountId)
        }
    }

    @objc private func handleMessageDeleted(_ notification: Notification) {
        guard let accountId = notification.userInfo?["account_id"] as? Int,
              let msgId = notification.userInfo?["message_id"] as? Int else { return }
        Self.removeNotificationsForMessage(msgId, accountId: accountId)
    }
}
