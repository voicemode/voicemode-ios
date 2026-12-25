import Testing
import UIKit
import WebKit
@testable import DcCore
@testable import deltachat_ios

/// The chat's message box in the Session tab: the chat's own, left standing over
/// the Session View, never moved or copied. In `DcTests`, whose account is the
/// selected one.
extension DcTests {
    @MainActor private func shown(_ tabs: ContactTabsViewController) -> (UIWindow, UINavigationController) {
        let scene = (UIApplication.shared.delegate as? AppDelegate)?.window?.windowScene
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow()
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        navigation.pushViewController(tabs, animated: false)
        return (window, navigation)
    }

    @MainActor private func all(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { all(in: $0) }
    }

    @MainActor private func press(_ tab: String, in tabs: ContactTabsViewController) throws {
        let button = try #require(all(in: tabs.view).compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "tab-\(tab)" }, "no tab \(tab)")
        button.sendActions(for: .primaryActionTriggered)
    }

    @MainActor private func layOut(_ tabs: ContactTabsViewController) {
        tabs.view.setNeedsLayout()
        tabs.view.layoutIfNeeded()
    }

    /// The Session tab's page, once the row has seen the chat's Session View: looked for up to five seconds.
    @MainActor private func sessionPage(of tabs: ContactTabsViewController) async throws -> WebxdcViewController? {
        func page() -> WebxdcViewController? { tabs.children.compactMap { $0 as? WebxdcViewController }.first { !$0.view.isHidden } }
        for _ in 0..<50 where page() == nil {
            try await Task.sleep(seconds: 0.1)
        }
        return page()
    }

    /// The message box's field for words, waited for: the box is drawn a moment after the chat.
    @MainActor private func field(of tabs: ContactTabsViewController) async throws -> UITextView? {
        func now() -> UITextView? { all(in: tabs.chat.view).compactMap { $0 as? UITextView }.first }
        for _ in 0..<30 where now() == nil {
            try await Task.sleep(seconds: 0.1)
        }
        return now()
    }

    /// A person's chat that holds a Session View, on the screen, with an agent's four tabs.
    @MainActor private func agentsContact() async throws -> (tabs: ContactTabsViewController, window: UIWindow, chatId: Int) {
        let chatId = try chatWithAPerson()
        let app = context.newMessage(viewType: DC_MSG_WEBXDC)
        app.setFile(filepath: try #require(Bundle.module.url(forResource: "session-view", withExtension: "xdc")).path)
        context.sendMessage(chatId: chatId, message: app)
        let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
        tabs.adjustFacts = { $0.agent = true }
        let (window, _) = shown(tabs)
        try await Task.sleep(seconds: 0.5)
        return (tabs, window, chatId)
    }

    @Test @MainActor func theMessageBoxStandsInSessionWhereItStoodInChat() async throws {
        let (tabs, window, _) = try await agentsContact()
        defer { window.isHidden = true }
        let row = try #require(tabs.view.subviews.compactMap { $0 as? ContactTabsRow }.first)
        let found = try await field(of: tabs)
        let box = try #require(found, "a person who can be written to has a message box")
        tabs.chat.draft.text = "Half a thought"
        try await Task.sleep(seconds: 0.3)
        layOut(tabs)
        let boxInChat = box.convert(box.bounds, to: tabs.view), rowInChat = row.frame
        let topInChat = try #require(tabs.chat.boxTop)
        #expect(!tabs.chat.onlyBox && !tabs.chat.messagesList.isHidden)

        // Session: the same box, the same place, the typed words in it; the messages away
        try press("session", in: tabs)
        let came = try await sessionPage(of: tabs)
        let page = try #require(came, "the chat's Session View is the tab's page")
        layOut(tabs)
        #expect(tabs.current == .session && tabs.chat.onlyBox)
        #expect(!tabs.chat.view.isHidden && tabs.chat.messagesList.isHidden, "the chat is there for its box, its messages away")
        let after = try await field(of: tabs)
        #expect(after === box && box.window != nil, "the very field typed in, never taken from the window")
        #expect(box.convert(box.bounds, to: tabs.view) == boxInChat, "where it stood in Chat: \(box.convert(box.bounds, to: tabs.view)), \(boxInChat)")
        #expect(tabs.chat.draft.text == "Half a thought" && box.text == "Half a thought")
        #expect(row.frame == rowInChat, "and the row has not moved")
        #expect(tabs.showsItsMessages, "the Session View shows the agent's words: no banner comes down over it")
        #expect(!page.keepsClearOfKeyboard, "the page's view ends over the box, so it wants no room for the keyboard besides")

        // the page ends 8 pt over the box, and the two share the touches
        #expect(tabs.chat.boxTop == topInChat)
        #expect(abs(topInChat - page.view.frame.maxY - 8) < 0.5, "the page ends 8 pt over the box: \(page.view.frame.maxY), \(topInChat)")
        #expect(tabs.view.subviews.firstIndex(of: page.view) ?? 99 < tabs.view.subviews.firstIndex(of: tabs.chat.view) ?? -1, "the chat's box lies over the page")
        let onPage = try #require(tabs.view.hitTest(CGPoint(x: tabs.view.bounds.midX, y: page.view.frame.midY), with: nil))
        #expect(onPage.isDescendant(of: page.view), "a touch in the middle is the Session View's: \(type(of: onPage))")
        let onBox = try #require(tabs.view.hitTest(CGPoint(x: boxInChat.midX, y: boxInChat.midY), with: nil))
        #expect(onBox.isDescendant(of: tabs.chat.view), "a touch on the box is the box's: \(type(of: onBox))")

        // the box grows: the page gives way, the chat does not move
        tabs.chat.draft.text = "one\ntwo\nthree\nfour"
        try await Task.sleep(seconds: 0.5)
        layOut(tabs)
        let tall = try #require(tabs.chat.boxTop)
        #expect(tall < topInChat - 20, "four lines make the box taller: \(tall), \(topInChat)")
        #expect(abs(tall - page.view.frame.maxY - 8) < 0.5, "and the page still ends 8 pt over it: \(page.view.frame.maxY)")
        #expect(tabs.chat.view.frame == tabs.view.bounds)
        tabs.chat.draft.text = "Half a thought"
        try await Task.sleep(seconds: 0.5)

        // Guide and Artifacts: no box, and no touch for it
        for tab in ["guide", "artifacts"] {
            try press(tab, in: tabs)
            layOut(tabs)
            #expect(tabs.chat.view.isHidden && !tabs.chat.onlyBox, "\(tab): the chat is away")
            let hit = tabs.view.hitTest(CGPoint(x: boxInChat.midX, y: boxInChat.midY), with: nil)
            #expect(hit?.isDescendant(of: tabs.chat.view) != true, "\(tab): where the box stood nothing of the chat takes a touch")
            #expect(row.frame == rowInChat, "\(tab): the row has not moved")
            #expect(!tabs.showsItsMessages)
            #expect(!tabs.shows(messageId: nil), "\(tab): and a message gets its banner")
            #expect(abs(topInChat - page.view.frame.maxY - 8) < 0.5, "\(tab): the Session page keeps its height, so nothing hops on the way back: \(page.view.frame.maxY)")
        }

        // back in Chat: the same field, the typed words, the messages
        try press("chat", in: tabs)
        layOut(tabs)
        #expect(!tabs.chat.onlyBox && !tabs.chat.view.isHidden && !tabs.chat.messagesList.isHidden)
        let last = try await field(of: tabs)
        #expect(last === box && box.text == "Half a thought")
        #expect(box.convert(box.bounds, to: tabs.view) == boxInChat)

        // the box grows while Chat is in front: the Session page follows out of sight, and is right before the person comes
        #expect(abs(topInChat - page.view.frame.maxY - 8) < 0.5)
        // Nothing is laid out by hand here: only the box's own word that it moved can bring the page along.
        tabs.chat.draft.text = "one\ntwo\nthree\nfour"
        for _ in 0..<30 where tabs.chat.boxTop == topInChat {
            try await Task.sleep(seconds: 0.1)
        }
        try await Task.sleep(seconds: 0.2)
        let tallInChat = try #require(tabs.chat.boxTop)
        #expect(tallInChat < topInChat - 20 && abs(tallInChat - page.view.frame.maxY - 8) < 0.5, "in Chat, four lines: \(page.view.frame.maxY), \(tallInChat)")
    }

    @Test @MainActor func aMessageSentFromSessionSaysWhatBecameOfIt() async throws {
        let (tabs, window, chatId) = try await agentsContact()
        defer { window.isHidden = true }
        var now: TimeInterval = 1000
        var word = (left: false, failed: false)
        tabs.clock = { now }
        tabs.wordOnSent = { _ in word }
        let name = context.getChat(chatId: chatId).name
        let line = try #require(all(in: tabs.view).compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "sent-line" })
        func says() -> String? { line.isHidden ? nil : line.configuration?.title }
        func send(_ text: String) throws -> Int {
            tabs.chat.draft.text = text
            #expect(tabs.chat.draft.send(), "the box sends \(text)")
            let id = tabs.chat.draft.lastSent
            tabs.chat.showSentMessage(id)
            return id
        }
        func coreSays(_ id: Int) async throws {
            NotificationCenter.default.post(name: Event.messageReadDeliveredFailedReaction, object: nil, userInfo: ["message_id": id, "chat_id": chatId])
            try await Task.sleep(seconds: 0.2)
        }

        // from Chat the bubble says it: no line
        let inChat = try send("From Chat")
        #expect(inChat > 0 && says() == nil)

        try press("session", in: tabs)
        let came = try await sessionPage(of: tabs)
        let page = try #require(came)
        layOut(tabs)
        let boxTop = try #require(tabs.chat.boxTop)
        #expect(says() == nil)
        word = (true, false)
        try await coreSays(inChat)
        #expect(says() == nil, "a message sent from Chat gets no line in Session, whatever becomes of it")
        word = (false, false)

        // sent from Session: the tab stays, the message is in the chat, and the line says so
        let first = try send("Do the thing")
        layOut(tabs)
        #expect(tabs.current == .session, "Session stays in front")
        #expect(first != inChat && context.getMessage(id: first).chatId == chatId && context.getMessage(id: first).text == "Do the thing")
        #expect(tabs.chat.draft.text.isEmpty, "the box is empty again")
        #expect(says() == "Sending" && !line.isUserInteractionEnabled)
        #expect(abs(line.frame.maxY - (boxTop - 8)) < 0.5, "the line is 8 pt clear of the box: \(line.frame), \(boxTop)")
        #expect(abs(page.view.frame.maxY - (line.frame.minY - 6)) < 0.5, "and the page ends over the line, never under it: \(page.view.frame.maxY)")
        #expect(line.frame.maxX <= tabs.view.bounds.maxX - 14 + 0.5 && line.frame.minX >= 14)

        // a word on another message is not its
        word = (true, false)
        try await coreSays(inChat)
        #expect(says() == "Sending")
        // it has left: "Sent to", three seconds
        try await coreSays(first)
        #expect(says() == "Sent to \(name)", "we say sent, never read")
        now += 2.9
        tabs.sentLineTick()
        #expect(says() == "Sent to \(name)")
        now += 0.2
        tabs.sentLineTick()
        layOut(tabs)
        #expect(says() == nil, "after three seconds it goes")
        #expect(abs(page.view.frame.maxY - (boxTop - 8)) < 0.5, "and the page has its room back: \(page.view.frame.maxY)")

        // it could not be sent: the line stays, and a tap on it goes to Chat, where it is
        word = (false, false)
        let second = try send("And this")
        #expect(says() == "Sending")
        word = (false, true)
        try await coreSays(second)
        #expect(says() == "Not sent. It's in Chat \u{203A}" && line.isUserInteractionEnabled)
        #expect(line.configuration?.baseForegroundColor == UIColor(hexString: "E6EDF3"), "a failure stands out: the text's colour")
        #expect(line.accessibilityLabel == "Not sent. It's in Chat", "VoiceOver says no arrow")
        now += 100
        tabs.sentLineTick()
        #expect(says() == "Not sent. It's in Chat \u{203A}", "a failure does not go by itself")
        line.sendActions(for: .primaryActionTriggered)
        #expect(tabs.current == .chat && says() == nil, "the tap leads to Chat, and the line has gone")
        try press("session", in: tabs)
        #expect(says() == nil, "back in Session it does not come again")

        // the person leaves the tab while it says Sending: gone, and a late word brings nothing back
        word = (false, false)
        let third = try send("A third")
        #expect(says() == "Sending" && line.configuration?.baseForegroundColor == ContactTabsRow.unlit, "and the grey is back")
        try press("guide", in: tabs)
        #expect(says() == nil)
        word = (true, false)
        try await coreSays(third)
        try press("session", in: tabs)
        #expect(says() == nil)
    }

    @Test @MainActor func inSessionTheChatIsThereForItsBoxAndReadsNothing() async throws {
        func arrives(_ text: String) -> Int {
            let msg = context.newMessage(viewType: DC_MSG_TEXT)
            msg.text = text
            return context.addDeviceMessage(label: nil, msg: msg)
        }
        func isNew(_ id: Int) -> Bool { context.getMessage(id: id).state == DC_STATE_IN_FRESH }
        func getsRead(_ id: Int) async throws -> Bool {
            for _ in 0..<50 where context.getMessage(id: id).state != DC_STATE_IN_SEEN {
                try await Task.sleep(seconds: 0.1)
            }
            return context.getMessage(id: id).state == DC_STATE_IN_SEEN
        }
        #expect(DcAccounts.shared.select(id: context.id))
        // The one chat a test can have another's message in is the device chat. It is given an agent's
        // tabs here; it has no message box, which the marks do not ask about.
        let waiting = arrives("Waiting when the contact opens")
        let chatId = context.getMessage(id: waiting).chatId
        #expect(isNew(waiting))
        let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
        tabs.adjustFacts = { $0.isDeviceTalk = false; $0.agent = true }
        tabs.select(.session) // as a tapped banner opens it
        let (window, navigation) = shown(tabs)
        defer { window.isHidden = true }
        try await Task.sleep(seconds: 1.5)

        // opened on Session: the chat is told it appeared, and marks nothing
        #expect(tabs.current == .session && tabs.chat.onlyBox && !tabs.chat.view.isHidden)
        #expect(!tabs.chat.isInitialViewWillAppear, "the chat was told it appears: its box works only then")
        #expect(isNew(waiting), "a message waiting when the contact opens on Session stays unread")
        #expect(dotted(tabs.view) == ["tab-chat"], "and Chat has its dot")
        #expect(context.getUnreadMessages(chatId: chatId) == 1, "nor is the chat counted as noticed")

        // one comes while Session is in front
        let inSession = arrives("While Session is in front")
        try await Task.sleep(seconds: 1)
        #expect(isNew(inSession) && isNew(waiting), "a message that comes in Session stays unread")

        // another screen over the contact and back: the chat appears again, in Session, and still marks nothing
        navigation.pushViewController(UIViewController(), animated: false)
        try await Task.sleep(seconds: 1)
        navigation.popViewController(animated: false)
        try await Task.sleep(seconds: 1)
        #expect(tabs.current == .session && isNew(inSession) && isNew(waiting))

        // Chat: no "appeared" comes, since it never went; the marks are made by hand
        try press("chat", in: tabs)
        #expect(try await getsRead(waiting), "Session to Chat reads what is in sight")
        #expect(try await getsRead(inSession))
        #expect(try await dotted(tabs.view, becomes: []) == [])
        for _ in 0..<30 where context.getUnreadMessages(chatId: chatId) != 0 {
            try await Task.sleep(seconds: 0.1)
        }
        #expect(context.getUnreadMessages(chatId: chatId) == 0)

        // and back in Session the next one stays unread again
        try press("session", in: tabs)
        let again = arrives("In Session once more")
        try await Task.sleep(seconds: 1)
        #expect(isNew(again))
        #expect(context.getUnreadMessages(chatId: chatId) == 1)

        // a banner tapped over a call: Chat comes to the front while the call's screen still covers it. The chat
        // is noticed then, or never, since nothing does it later; it is seen only once the screen has gone.
        let call = try #require((UIApplication.shared.delegate as? AppDelegate)?.callWindow)
        call.isHidden = false
        defer { call.isHidden = true }
        try press("chat", in: tabs)
        for _ in 0..<30 where context.getUnreadMessages(chatId: chatId) != 0 {
            try await Task.sleep(seconds: 0.1)
        }
        #expect(context.getUnreadMessages(chatId: chatId) == 0, "noticed, though a call's screen lies over it")
        #expect(context.getMessage(id: again).state != DC_STATE_IN_SEEN, "but not seen")
        call.isHidden = true
        #expect(try await getsRead(again), "seen when the call's screen has gone")
        navigation.setViewControllers([UIViewController()], animated: false)
        try await Task.sleep(seconds: 0.5)
    }

    @Test @MainActor func searchAndSelectEndOnTheWayToSession() async throws {
        let (tabs, window, _) = try await agentsContact()
        defer { window.isHidden = true }
        _ = try await field(of: tabs)
        tabs.chat.draft.text = "Still here"
        tabs.chat.setEditing(isEditing: true)
        layOut(tabs)
        #expect(tabs.chat.hidesTabsRow, "select puts its own bar where the box is")
        let none = try await field(of: tabs)
        _ = none
        tabs.select(.session) // a banner tapped while selecting
        let came = try await sessionPage(of: tabs)
        _ = try #require(came)
        try await Task.sleep(seconds: 0.5)
        layOut(tabs)
        #expect(tabs.current == .session && !tabs.chat.hidesTabsRow && !tabs.chat.draft.isEditing, "select has ended")
        let box = try await field(of: tabs)
        #expect(box?.window != nil && tabs.chat.draft.text == "Still here", "the plain box, with the draft still in it")
        let row = try #require(tabs.view.subviews.compactMap { $0 as? ContactTabsRow }.first)
        #expect(row.alpha == 1, "and the row is back")
    }

    /// The page's view ends over the message box, which rides on the keyboard: room for the keyboard inside
    /// the page as well would let the person drag it up over nothing. An app on a screen of its own keeps that room.
    @Test @MainActor func theSessionPageGetsNoRoomForAKeyboardItNeverLiesUnder() async throws {
        let (tabs, window, _) = try await agentsContact()
        defer { window.isHidden = true }
        let sessionId = try #require(context.getChatMedia(chatId: tabs.chatId, messageType: DC_MSG_WEBXDC, messageType2: 0, messageType3: 0).last)
        try press("session", in: tabs)
        let found = try await sessionPage(of: tabs)
        let inTab = try #require(found, "the Session tab shows the Session View")
        let alone = WebxdcViewController(dcContext: context, messageId: sessionId)
        alone.loadViewIfNeeded()
        let keyboard = CGRect(x: 0, y: 500, width: 400, height: 336)
        for name in [UIResponder.keyboardDidShowNotification, UIResponder.keyboardDidHideNotification] {
            NotificationCenter.default.post(name: name, object: nil, userInfo: [
                UIResponder.keyboardFrameBeginUserInfoKey: NSValue(cgRect: keyboard),
                UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keyboard),
                UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.25),
                UIResponder.keyboardAnimationCurveUserInfoKey: NSNumber(value: 7),
                UIResponder.keyboardIsLocalUserInfoKey: NSNumber(value: true),
            ])
            #expect(alone.webView.scrollView.contentInset.bottom == 336, "an app on its own screen, as before")
            #expect(inTab.webView.scrollView.contentInset.bottom == 0, "\(name.rawValue)")
        }
    }
}
