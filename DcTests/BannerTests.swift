import Testing
import UIKit
import UserNotifications
@testable import DcCore
@testable import deltachat_ios

/// What earns a banner, and where a tap on one leads.
@Suite struct BannerTests {
    private func content(_ userInfo: [String: Any], title: String = "Dana", body: String = "Hello") -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = userInfo
        return content
    }

    private let message: [String: Any] = ["account_id": 1, "chat_id": 12, "message_id": 34]

    @Test func aPushWithNoMessageBehindItShowsNothingInFront() {
        // what the relay sends to wake the extension: words, and nothing a tap could open
        let push = content(["aps": ["mutable-content": 1]], title: "", body: "You have new messages")
        #expect(NotificationManager.isBarePush(push))
        #expect(!NotificationManager.isBarePush(content(message)))
        for inSight in [true, false] {
            for underACall in [true, false] {
                #expect(NotificationManager.howToShow(push, inSight: inSight, underACall: underACall) == [])
            }
        }
    }

    @Test func aMessageHasABannerUnlessHeIsLookingAtIt() {
        let banner: UNNotificationPresentationOptions = [.badge, .banner, .list, .sound]
        #expect(NotificationManager.howToShow(content(message), inSight: false, underACall: false) == banner)
        #expect(NotificationManager.howToShow(content(message), inSight: true, underACall: false) == [.badge])
        #expect(NotificationManager.howToShow(content(message), inSight: true, underACall: true) == banner, "the call's screen covers the chat")
        var call = message
        call["answer_call"] = true
        #expect(NotificationManager.howToShow(content(call), inSight: true, underACall: false) == banner, "a call always rings")
    }

    @Test func theSameWordsAgainAreNoNews() {
        #expect(!NotificationManager.tellsMore(content(message), than: content(message)))
        #expect(NotificationManager.tellsMore(content(message, body: "Hello, edited"), than: content(message)))
        #expect(NotificationManager.tellsMore(content(message, title: "Dana K"), than: content(message)))
    }
}

extension DcTests {
    /// A Session View in a person's chat, and a line of text after it. (Saved Messages has no Session tab.)
    private func chatWithASessionView() throws -> (chatId: Int, view: Int, text: Int) {
        let chatId = try chatWithAPerson()
        let app = context.newMessage(viewType: DC_MSG_WEBXDC)
        app.setFile(filepath: try #require(Bundle.module.url(forResource: "session-view", withExtension: "xdc")).path)
        let view = context.sendMessage(chatId: chatId, message: app)
        let line = context.newMessage(viewType: DC_MSG_TEXT)
        line.text = "A line after it"
        return (chatId, view, context.sendMessage(chatId: chatId, message: line))
    }

    /// A Session View has a new summary at every step of the agent, and core says each time that its message changed.
    @Test func anAppsNewSummaryIsNoNewBanner() throws {
        let (chatId, view, _) = try chatWithASessionView()
        func content() throws -> UNNotificationContent {
            try #require(UNMutableNotificationContent(forMessage: context.getMessage(id: view), chat: context.getChat(chatId: chatId), context: context))
        }
        let first = try content()
        #expect(!NotificationManager.isBarePush(first), "a notification made for a message names its account")
        #expect(context.sendWebxdcStatusUpdate(msgId: view, payload: #"{"payload": {"n": 1}, "summary": "Read the notes"}"#))
        #expect(context.getMessage(id: view).getWebxdcInfoDict()["summary"] as? String == "Read the notes")
        #expect(!NotificationManager.tellsMore(try content(), than: first))
    }

    @Test @MainActor func aTapOnABannerLeadsToItsMessage() async throws {
        let (chatId, view, text) = try chatWithASessionView()
        let app = try #require(UIApplication.shared.delegate as? AppDelegate)
        app.reloadDcContext()
        let coordinator = try #require(app.appCoordinator)
        let navigation = coordinator.navigationController
        func contact() -> ContactTabsViewController? { navigation.viewControllers.last as? ContactTabsViewController }
        defer { navigation.popToRootViewController(animated: false) }

        // the contact is not open: it opens, and the Session View's banner opens it on Session
        #expect(contact() == nil)
        coordinator.showMessage(view, chatId: chatId)
        let opened = try #require(contact())
        #expect(opened.chatId == chatId)
        #expect(navigation.viewControllers.count == 2)
        try await Task.sleep(seconds: 1)
        #expect(opened.current == .session)

        // it is open, on another tab: the same screen, and the message's own tab comes to the front
        coordinator.showMessage(text, chatId: chatId)
        #expect(contact() === opened, "no second screen for a contact that is open")
        #expect(opened.current == .chat)
        opened.select(.artifacts)
        #expect(!coordinator.isShowing(text, chatId: chatId, accountId: context.id), "on Artifacts a message of this chat gets its banner")
        // and Chat is not brought to the front on the way: it would mark its messages read, unseen.
        // In Session the chat's view is there for its message box, so the watch is on its messages:
        // they are in sight when neither that view nor their list is hidden.
        var viewHidden = opened.chat.view.isHidden, listHidden = opened.chat.messagesList.isHidden, messagesCameUp = false
        let watchView = opened.chat.view.observe(\.isHidden, options: [.new]) { _, change in
            viewHidden = change.newValue ?? viewHidden
            if !viewHidden && !listHidden { messagesCameUp = true }
        }
        let watchList = opened.chat.messagesList.observe(\.isHidden, options: [.new]) { _, change in
            listHidden = change.newValue ?? listHidden
            if !viewHidden && !listHidden { messagesCameUp = true }
        }
        #expect(viewHidden && !listHidden, "on Artifacts the chat's view is away")
        coordinator.showMessage(view, chatId: chatId)
        #expect(contact() === opened)
        #expect(opened.current == .session)
        #expect(!viewHidden && listHidden, "in Session the chat is there with its box, its messages away")
        #expect(!messagesCameUp, "a tap on the Session View's banner goes straight to Session")
        #expect(coordinator.isShowing(text, chatId: chatId, accountId: context.id), "the Session View shows its words: no banner comes down over it")
        // the watch can tell: a line of text does bring the messages up
        coordinator.showMessage(text, chatId: chatId)
        #expect(messagesCameUp)
        #expect(coordinator.isShowing(text, chatId: chatId, accountId: context.id))
        watchView.invalidate()
        watchList.invalidate()
        opened.select(.session)

        // a banner that names no message still leads to the chat
        coordinator.showMessage(nil, chatId: chatId)
        #expect(contact() === opened)
        #expect(opened.current == .chat)

        // and from the list a line of text opens the contact on Chat
        navigation.popToRootViewController(animated: false)
        coordinator.showMessage(text, chatId: chatId)
        try await Task.sleep(seconds: 1)
        #expect(contact()?.current == .chat)
        #expect(contact() !== opened)
    }

    /// Over Session an agent's words, pictures and files come in silence: the Session View shows the words, and the
    /// gold dot says the rest. A request for approval it does not show, and the agent stands still until the answer.
    @Test @MainActor func aRequestForHisApprovalGetsItsBannerOverSession() async throws {
        let (chatId, view, _) = try chatWithASessionView()
        let app = try #require(UIApplication.shared.delegate as? AppDelegate)
        app.reloadDcContext()
        let coordinator = try #require(app.appCoordinator)
        defer { coordinator.navigationController.popToRootViewController(animated: false) }
        coordinator.showMessage(view, chatId: chatId)
        let opened = try #require(coordinator.navigationController.viewControllers.last as? ContactTabsViewController)
        try await Task.sleep(seconds: 1)

        // a test can have another's message only in the device chat; which chat it lies in plays no part here
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func comes(_ type: Int32, _ name: String, _ bytes: Data) throws -> Int {
            let file = folder.appendingPathComponent(name)
            try bytes.write(to: file)
            let message = context.newMessage(viewType: type)
            message.setFile(filepath: file.path)
            return context.addDeviceMessage(label: nil, msg: message)
        }
        func silent(_ id: Int, account: Int? = nil) throws -> Bool {
            let message = context.getMessage(id: id)
            let content = try #require(UNMutableNotificationContent(forMessage: message, chat: context.getChat(chatId: message.chatId), context: context))
            #expect(content.userInfo["message_id"] as? Int == id && content.userInfo["account_id"] as? Int == context.id, "what the app reads when it comes")
            let inSight = coordinator.isShowing(id, chatId: chatId, accountId: account ?? context.id)
            let options = NotificationManager.howToShow(content, inSight: inSight, underACall: false)
            #expect(options == [.badge] || options == [.badge, .banner, .list, .sound])
            return options == [.badge]
        }
        let words = context.newMessage(viewType: DC_MSG_TEXT)
        words.text = "The tests are green"
        let ask = "do: start-agent\nseat: ada\nhost: studio\nexpires: 2099-01-01T00:00:00Z"
        let request = try ApprovalKeyTests.signedMail(ask)
        let changed = Data(String(decoding: request, as: UTF8.self).replacingOccurrences(of: "host: studio", with: "host: laptop").utf8)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }

        let quiet = [("words", context.addDeviceMessage(label: nil, msg: words)),
                     ("a picture", try comes(DC_MSG_IMAGE, "picture.png", picture)),
                     ("a file", try comes(DC_MSG_FILE, "notes.txt", Data("notes".utf8))),
                     ("an atom that asks for nothing", try comes(DC_MSG_FILE, "finding.eml", ApprovalKeyTests.signedMail(type: "finding")))]
        let loud = [("a request", try comes(DC_MSG_FILE, "request.eml", request)),
                    ("a request that was changed", try comes(DC_MSG_FILE, "changed.eml", changed)),
                    ("a request the app can't read", try comes(DC_MSG_FILE, "odd.eml", ApprovalKeyTests.signedMail("start the agent, please")))]

        #expect(opened.current == .session && opened.showsItsMessages)
        for (what, id) in quiet { #expect(try silent(id), "over Session: \(what)") }
        for (what, id) in loud { #expect(try !silent(id), "over Session: \(what)") }
        // in Chat the person sees the card itself
        opened.select(.chat)
        for (what, id) in quiet + loud { #expect(try silent(id), "in Chat: \(what)") }
        // the same chat number in another profile is somebody else's
        #expect(try !silent(quiet[0].1, account: secondaryContext.id))
        opened.select(.artifacts)
        for (what, id) in quiet + loud { #expect(try !silent(id), "on Artifacts: \(what)") }
    }
}
