import Testing
import UIKit
import WebKit
@testable import DcCore
@testable import deltachat_ios

/// The Guide, Session and Artifacts tabs of a contact. Looking at a tab sends
/// nothing; "Start the guide" sends one message; and the guide then lives in
/// its tab, never on a second screen, as the chat's newest Session View does
/// in its own. In `DcTests`, whose account is the selected one.
extension DcTests {
    /// A one-to-one chat with a person: the second account, by its own card.
    func chatWithAPerson() throws -> Int {
        let card = FileManager.default.temporaryDirectory.appendingPathComponent("tabs-\(UUID().uuidString).vcf")
        try #require(secondaryContext.makeVCard(contactIds: [Int(DC_CONTACT_ID_SELF)])).write(to: card)
        defer { try? FileManager.default.removeItem(at: card) }
        let contact = try #require(context.importVcard(path: card.path)?.first)
        // a new account is the selected one from its birth, and the app passes on the selected account's events alone
        #expect(DcAccounts.shared.select(id: context.id))
        return context.createChatByContactId(contactId: contact)
    }

    /// What the page says of itself, asked until it says `wanted` or three seconds are up.
    @MainActor private func says(_ web: WKWebView, _ script: String, _ wanted: String) async throws -> String {
        var answer = await ask(web, script)
        for _ in 0..<15 where answer != wanted {
            try await Task.sleep(seconds: 0.2)
            answer = await ask(web, script)
        }
        return answer
    }

    /// The contact's screen on a window, as the list pushes it.
    @MainActor private func onScreen(_ tabs: ContactTabsViewController) -> (UIWindow, UINavigationController) {
        let scene = (UIApplication.shared.delegate as? AppDelegate)?.window?.windowScene
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow()
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        navigation.pushViewController(tabs, animated: false)
        return (window, navigation)
    }

    @MainActor private func buttons(in view: UIView) -> [UIButton] {
        view.subviews.flatMap { sub in (sub as? UIButton).map { [$0] } ?? buttons(in: sub) }
    }

    /// The row as the person sees it: its buttons, left to right.
    @MainActor private func row(of tabs: ContactTabsViewController) -> [String] {
        buttons(in: tabs.view).compactMap(\.accessibilityIdentifier).filter { $0.hasPrefix("tab-") }
    }

    /// A tap on the button with this identifier, where it is in the contact's screen.
    @MainActor private func tap(_ identifier: String, in tabs: ContactTabsViewController) throws {
        let button = try #require(buttons(in: tabs.view).first { $0.accessibilityIdentifier == identifier }, "no button \(identifier)")
        button.sendActions(for: .primaryActionTriggered)
    }

    /// Artifacts' list of apps, its last page, turned to.
    @MainActor private func appsPage(of tabs: ContactTabsViewController) throws -> FilesViewController {
        let media = try #require(front(of: tabs) as? AllMediaViewController)
        media.show(pageOf: DC_MSG_WEBXDC)
        let apps = try #require(media.viewControllers?.first as? FilesViewController)
        #expect(apps.type1 == DC_MSG_WEBXDC)
        return apps
    }

    /// The tab's screen in front: the one child whose view is shown. In Session the chat is there
    /// too, with its message box alone: that is not a screen in front.
    @MainActor private func front(of tabs: ContactTabsViewController) -> UIViewController? {
        let shown = tabs.children.filter { $0.viewIfLoaded?.superview === tabs.view && $0.view.isHidden == false && !($0 === tabs.chat && tabs.chat.onlyBox) }
        return shown.count == 1 ? shown[0] : nil
    }

    /// What the page answers to this script, as words.
    @MainActor private func ask(_ web: WKWebView, _ script: String) async -> String {
        await withCheckedContinuation { done in
            web.evaluateJavaScript(script) { value, error in
                done.resume(returning: error.map { "error: \($0.localizedDescription)" } ?? "\(value ?? "nil")")
            }
        }
    }

    /// Waits for the page, up to ten seconds, and says whether it came.
    @MainActor private func loaded(_ web: WKWebView) async throws -> Bool {
        for _ in 0..<50 where web.isLoading || web.url == nil {
            try await Task.sleep(seconds: 0.2)
        }
        return !web.isLoading && web.url != nil
    }

    /// The keyboard comes up over the lower 300 pt, or goes.
    @MainActor private func keyboard(up: Bool, over tabs: ContactTabsViewController) {
        let screen = tabs.view.convert(tabs.view.bounds, to: nil)
        let keys = CGRect(x: screen.minX, y: screen.maxY - 300, width: screen.width, height: 300)
        NotificationCenter.default.post(
            name: up ? UIResponder.keyboardWillChangeFrameNotification : UIResponder.keyboardWillHideNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keys), UIResponder.keyboardAnimationDurationUserInfoKey: 0.0])
    }

    @Test @MainActor func theGuideTabSendsOnlyWhenHeStartsTheGuide() async throws {
        try #require(GuideXdc.bundled != nil, "the app under test carries Assets/guide.xdc")
        let chatId = try chatWithAPerson()
        #expect(context.getChat(chatId: chatId).canSend)
        func messages() -> [Int] { context.getChatMsgs(chatId: chatId, flags: 0) }

        let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
        let (window, navigation) = onScreen(tabs)
        defer { window.isHidden = true }
        #expect(row(of: tabs) == ["tab-chat", "tab-artifacts"], "a person has two tabs")

        // an agent whose chat holds no guide (a test cannot give a contact a status)
        tabs.adjustFacts = { $0.agent = true }
        tabs.reloadTabs()
        #expect(row(of: tabs) == ["tab-chat", "tab-session", "tab-guide", "tab-artifacts"], "an agent has Session and Guide between them")

        let before = messages()
        try tap("tab-guide", in: tabs)
        #expect(tabs.current == .guide)
        #expect(front(of: tabs) is GuideStartViewController, "with no guide in the chat the tab shows the page that offers one")
        try tap("tab-chat", in: tabs)
        try tap("tab-guide", in: tabs)
        try await Task.sleep(seconds: 1)
        #expect(messages() == before, "looking at the Guide tab sends nothing")
        #expect(GuideXdc.find(in: context, chatId: chatId) == nil)

        let startButton = try #require(buttons(in: tabs.view).first { $0.accessibilityIdentifier == "start-the-guide" })
        #expect(startButton.configuration?.baseForegroundColor == ContactTabsRow.ink, "its words are dark on the gold")
        let startFont = startButton.configuration?.titleTextAttributesTransformer?(AttributeContainer()).uiKit.font
        let startWeight = (startFont?.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat
        #expect((startWeight ?? 0) > UIFont.Weight.medium.rawValue + 0.01, "and semibold: \(String(describing: startWeight))")

        try tap("start-the-guide", in: tabs)
        let after = messages()
        #expect(after.count == before.count + 1, "Start the guide sends one message")
        let guideId = try #require(after.last)
        #expect(context.getMessage(id: guideId).type == DC_MSG_WEBXDC)
        #expect(GuideXdc.find(in: context, chatId: chatId) == guideId, "and it is the guide the app carries")
        #expect(tabs.current == .guide)
        let guide = try #require(front(of: tabs) as? WebxdcViewController, "the tab's screen is the guide now")
        #expect(guide.messageId == guideId)
        #expect(row(of: tabs) == ["tab-chat", "tab-session", "tab-guide", "tab-artifacts"])

        // the person leaves the tab before its page has come: the page still learns that it is at the back
        #expect(guide.webView.url == nil, "the page has not come yet")
        try tap("tab-chat", in: tabs)
        #expect(try await loaded(guide.webView), "the guide's page loads, also at the back")
        #expect(try await says(guide.webView, "document.hidden", "1") == "1", "a page that loads at the back says it is hidden")
        try tap("tab-guide", in: tabs)
        #expect(try await says(guide.webView, "document.hidden", "0") == "0")

        // a web page lays itself out to the edge of its view: the view ends 8 pt above the row
        tabs.view.setNeedsLayout()
        tabs.view.layoutIfNeeded()
        let rowView = try #require(tabs.view.subviews.first { $0 is ContactTabsRow })
        #expect(abs(rowView.frame.minY - guide.view.frame.maxY - 8) < 0.5, "the guide's view ends 8 pt above the row: \(guide.view.frame.maxY) and \(rowView.frame.minY)")
        #expect(tabs.chat.view.frame == tabs.view.bounds, "the chat keeps the whole screen")
        // with the keyboard up the row is gone, and the page has the whole height
        keyboard(up: true, over: tabs)
        #expect(guide.view.frame == tabs.view.bounds, "with the keyboard up the guide's view is the whole screen")
        keyboard(up: false, over: tabs)
        #expect(abs(rowView.frame.minY - guide.view.frame.maxY - 8) < 0.5, "and with it down, 8 pt above the row again")

        // there is no second tap: the start page went, and asking again finds the same message
        #expect(!buttons(in: tabs.view).contains { $0.accessibilityIdentifier == "start-the-guide" })
        #expect(GuideXdc.findOrSend(in: context, chatId: chatId) == guideId)
        #expect(messages() == after, "asking for the guide again sends none")

        // the person's place in the page: a mark a second load would wipe
        #expect(try await loaded(guide.webView), "the guide's page loads")
        let home = guide.webView.url
        #expect(await ask(guide.webView, "window.tabsTestMark = 7") == "7")
        #expect(tabs.view.backgroundColor == .black, "a web page's tab stands on black, to the header and the row")

        // at the back the page says it is hidden and its sound is held, and it goes on drawing
        let sound = "(window.tabsTestSound = window.tabsTestSound || new (window.AudioContext || window.webkitAudioContext)()).state"
        let heard = "window.tabsTestHeard || ''"
        _ = await ask(guide.webView, sound + "; window.tabsTestSound.resume(); window.tabsTestTicks = 0; setInterval(function(){ window.tabsTestTicks++ }, 50); "
            + "document.addEventListener('visibilitychange', function(){ window.tabsTestHeard = (window.tabsTestHeard || '') + (document.hidden ? 'h' : 'v') }); 1")
        #expect(try await says(guide.webView, sound, "running") == "running", "in front the page may sound")
        #expect(await ask(guide.webView, "document.hidden") == "0", "in front the page counts itself seen")
        try tap("tab-chat", in: tabs)
        #expect(tabs.view.backgroundColor != .black)
        #expect(try await says(guide.webView, "document.hidden", "1") == "1", "at the back the page says it is hidden: no false 'seen'")
        #expect(await ask(guide.webView, "document.visibilityState") == "hidden")
        #expect(await ask(guide.webView, heard) == "h", "and its own listener heard the change, as the guide's does")
        #expect(try await says(guide.webView, sound, "interrupted") == "interrupted", "its sound is held")
        let ticks = Int(await ask(guide.webView, "window.tabsTestTicks")) ?? -1
        try await Task.sleep(seconds: 1)
        let later = Int(await ask(guide.webView, "window.tabsTestTicks")) ?? -1
        #expect(later - ticks >= 10, "its timers go on at the back, so what is sent to it is drawn: \(later - ticks) ticks in a second, of 20")
        try tap("tab-guide", in: tabs)
        #expect(try await says(guide.webView, "document.hidden", "0") == "0", "in front again it is seen")
        #expect(await ask(guide.webView, heard) == "hv")
        #expect(try await says(guide.webView, sound, "running") == "running", "and may sound")

        // coming back to the tab is the same screen, and sends nothing more
        try tap("tab-chat", in: tabs)
        try tap("tab-guide", in: tabs)
        try await Task.sleep(seconds: 1)
        #expect(front(of: tabs) === guide, "coming back to Guide finds the screen left there")
        #expect(messages() == after, "looking at the guide sends nothing")
        #expect(guide.webView.url == home)
        #expect(await ask(guide.webView, "window.tabsTestMark") == "7", "Guide, Chat, Guide: the page was not loaded again")

        // another screen over the contact and back, as after a look at the profile
        navigation.pushViewController(UIViewController(), animated: false)
        try await Task.sleep(seconds: 1)
        #expect(try await says(guide.webView, sound, "interrupted") == "interrupted", "under another screen the guide is silent too")
        #expect(await ask(guide.webView, "document.hidden") == "1")
        navigation.popViewController(animated: false)
        try await Task.sleep(seconds: 1)
        #expect(tabs.current == .guide)
        #expect(front(of: tabs) === guide)
        #expect(try await says(guide.webView, sound, "running") == "running")
        #expect(guide.webView.url == home)
        #expect(await ask(guide.webView, "window.tabsTestMark") == "7", "Guide, a screen over it, back: the page was not loaded again")
        let header = (tabs.navigationItem.rightBarButtonItems ?? []).compactMap(\.accessibilityLabel)
        #expect(!header.contains("Guide"), "inside the tabs the header has no guide button: \(header)")

        // the chat holds the guide now: the tab stays, agent or not
        try tap("tab-chat", in: tabs)
        tabs.adjustFacts = nil
        tabs.reloadTabs()
        #expect(row(of: tabs) == ["tab-chat", "tab-guide", "tab-artifacts"], "a chat that holds the guide has three tabs")

        // a tap on the guide's bubble in the chat goes to the tab: no second screen
        tabs.chat.showWebxdcViewFor(message: context.getMessage(id: guideId))
        #expect(tabs.current == .guide)
        #expect(front(of: tabs) === guide)
        #expect(navigation.viewControllers.count == 2, "nothing was pushed over the contact")

        // its row in Artifacts' list of apps goes to the tab as well
        try tap("tab-artifacts", in: tabs)
        let apps = try appsPage(of: tabs)
        apps.showWebxdcViewFor(message: context.getMessage(id: guideId))
        #expect(tabs.current == .guide)
        #expect(front(of: tabs) === guide)
        #expect(navigation.viewControllers.count == 2, "nothing was pushed over the contact")
        #expect(await ask(guide.webView, "window.tabsTestMark") == "7", "and the page is as it was left")

        // a link in the chat that names a page of the guide opens that page, in the tab
        try tap("tab-chat", in: tabs)
        #expect(tabs.showInTab(messageId: guideId, href: "index.html#walk"))
        #expect(tabs.current == .guide)
        #expect(front(of: tabs) === guide)
        #expect(guide.href == "index.html#walk")

        // a notification for the guide makes the contact's screen and asks before it is shown: it opens on Guide
        weak var leftScreen: ContactTabsViewController?
        weak var leftGuide: WebxdcViewController?
        do {
            let fromLink = ContactTabsViewController(dcContext: context, chatId: chatId, highlightedMsg: guideId)
            #expect(fromLink.showInTab(messageId: guideId))
            #expect(!fromLink.isViewLoaded)
            navigation.pushViewController(fromLink, animated: false)
            try await Task.sleep(seconds: 1)
            #expect(fromLink.current == .guide)
            #expect((front(of: fromLink) as? WebxdcViewController)?.messageId == guideId, "a contact opened for its guide starts on the Guide tab")
            #expect(row(of: fromLink) == ["tab-chat", "tab-guide", "tab-artifacts"])
            leftScreen = fromLink
            leftGuide = front(of: fromLink) as? WebxdcViewController
            navigation.popViewController(animated: false)
        }
        // Back lets the contact's screen go, and its guide with it: a copy left alive stays joined
        try await Task.sleep(seconds: 1)
        #expect(leftScreen == nil, "after Back the contact's screen is gone")
        #expect(leftGuide == nil, "and its guide's screen with it")

        // another app in the chat is not the guide's tab, and leaves the guide's screen alone
        let chess = context.newMessage(viewType: DC_MSG_WEBXDC)
        chess.setFile(filepath: try #require(Bundle.module.url(forResource: "chess", withExtension: "xdc")).path)
        context.sendMessage(chatId: chatId, message: chess)
        tabs.reloadTabs()
        #expect(tabs.showInTab(messageId: chess.id) == false, "an app that is not the guide opens on its own screen")
        #expect(front(of: tabs) === guide, "a new message does not make the guide's screen again")

        // the guide's message deleted while its tab is in front: the page that offers one is back
        context.deleteMessage(msgId: guideId)
        tabs.reloadTabs()
        #expect(tabs.current == .guide)
        #expect(front(of: tabs) is GuideStartViewController, "with the guide deleted the tab offers one again")
        #expect(tabs.showInTab(messageId: guideId) == false)

        // the screens go before the suite removes its account
        navigation.setViewControllers([UIViewController()], animated: false)
        try await Task.sleep(seconds: 1)
    }

    /// The gold dots, by the core's own events where a test can have them. What
    /// a test cannot have is a message from somebody else in this chat: for
    /// those the app's own note is posted, as `events.swift` posts it.
    @Test @MainActor func aGoldDotSaysWhereSomethingNewIs() async throws {
        try #require(GuideXdc.bundled != nil, "the app under test carries Assets/guide.xdc")
        let chatId = try chatWithAPerson()
        func came(_ id: Int) {
            NotificationCenter.default.post(name: Event.incomingMessage, object: nil,
                                            userInfo: ["message_id": id, "chat_id": chatId, "account_id": context.id])
        }
        func moves(_ id: Int) -> Bool { context.sendWebxdcStatusUpdate(msgId: id, payload: "{\"payload\":{\"n\":1}}") }
        func sendPicture() throws -> Int {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("dot-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: file) }
            try #require(SoundwaveButton.sign(side: 40).pngData()).write(to: file)
            let msg = context.newMessage(viewType: DC_MSG_IMAGE)
            msg.setFile(filepath: file.path)
            return context.sendMessage(chatId: chatId, message: msg)
        }
        func sendFile() throws -> Int {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("dot-\(UUID().uuidString).txt")
            defer { try? FileManager.default.removeItem(at: file) }
            try Data("a file".utf8).write(to: file)
            let msg = context.newMessage(viewType: DC_MSG_FILE)
            msg.setFile(filepath: file.path)
            return context.sendMessage(chatId: chatId, message: msg)
        }
        let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
        tabs.adjustFacts = { $0.agent = true }
        let (window, navigation) = onScreen(tabs)
        defer { window.isHidden = true }

        // the person's own messages, whatever is in them, light nothing
        let guideId = try #require(GuideXdc.findOrSend(in: context, chatId: chatId))
        let sessionId = try sendSessionView(to: chatId)
        let picture = try sendPicture()
        try await Task.sleep(seconds: 1)
        #expect(dotted(tabs.view) == [], "what the person sent is not news")

        // a Session View is updated all the time: no dot
        #expect(moves(sessionId))
        try await Task.sleep(seconds: 1)
        #expect(dotted(tabs.view) == [], "a Session View's updates light nothing")

        // the guide moves while the person reads the chat: the core's own event
        let guideButton = try #require(buttons(in: tabs.view).first { $0.accessibilityIdentifier == "tab-guide" })
        tabs.view.layoutIfNeeded()
        let sign = try #require(guideButton.imageView)
        let signWas = sign.frame, wordWas = try #require(guideButton.titleLabel).frame
        #expect(moves(guideId))
        #expect(try await dotted(tabs.view, becomes: ["tab-guide"]) == ["tab-guide"], "the guide moved: a dot")
        #expect(tabs.current == .chat, "and the person stays put")
        #expect(guideButton.accessibilityLabel == "Guide" && guideButton.accessibilityValue == "New", "VoiceOver says Guide, New")
        tabs.view.layoutIfNeeded()
        let dot = try #require(guideButton.subviews.first { $0.accessibilityIdentifier == "dot" })
        #expect(dot.bounds.size == CGSize(width: 8, height: 8))
        #expect(abs(dot.center.x - sign.frame.midX - 19) < 0.6 && abs(dot.center.y - sign.frame.midY + 9) < 0.6,
                "19 right of the sign's centre and 9 up: \(dot.center), \(sign.frame)")
        #expect(sign.frame == signWas && guideButton.titleLabel?.frame == wordWas, "it moves neither the sign nor the word")

        // another session's view is news
        came(sessionId)
        #expect(try await dotted(tabs.view, becomes: ["tab-session", "tab-guide"]) == ["tab-session", "tab-guide"])

        // a picture that comes before the person's eyes in the chat is no news; one that comes behind Guide is
        came(picture)
        try await Task.sleep(seconds: 1)
        #expect(dotted(tabs.view) == ["tab-session", "tab-guide"], "the person saw it come, in the chat")
        try tap("tab-guide", in: tabs)
        #expect(dotted(tabs.view) == ["tab-session"], "opening Guide puts out its own dot, at once, and no other")
        #expect(guideButton.accessibilityValue == nil)
        came(picture)
        #expect(try await dotted(tabs.view, becomes: ["tab-session", "tab-artifacts"]) == ["tab-session", "tab-artifacts"])
        #expect(moves(guideId))
        try await Task.sleep(seconds: 1)
        #expect(dotted(tabs.view) == ["tab-session", "tab-artifacts"], "the guide moved before the person's eyes")
        try tap("tab-artifacts", in: tabs)
        let media = try #require(front(of: tabs) as? AllMediaViewController)
        #expect(media.viewControllers?.first is GalleryViewController, "the dot was a picture's: Gallery")
        try tap("tab-session", in: tabs)
        // a file comes behind Session: the dot opens Artifacts where the file is, not on the page left there
        came(try sendFile())
        #expect(try await dotted(tabs.view, becomes: ["tab-artifacts"]) == ["tab-artifacts"])
        try tap("tab-artifacts", in: tabs)
        #expect((media.viewControllers?.first as? FilesViewController)?.type1 == DC_MSG_FILE, "a dot for a file opens on Files")
        // a file lights the dot; a picture seen to come after it, in the chat, lights nothing and does not move the page
        try tap("tab-session", in: tabs)
        media.show(pageOf: DC_MSG_AUDIO)
        came(try sendFile())
        #expect(try await dotted(tabs.view, becomes: ["tab-artifacts"]) == ["tab-artifacts"])
        try tap("tab-chat", in: tabs)
        came(picture)
        try await Task.sleep(seconds: 1)
        #expect(dotted(tabs.view) == ["tab-artifacts"], "the file's dot stays")
        try tap("tab-artifacts", in: tabs)
        #expect((media.viewControllers?.first as? FilesViewController)?.type1 == DC_MSG_FILE, "the page of what lit the dot")
        // with no dot it stays on the page left there, whatever came before
        try tap("tab-session", in: tabs)
        media.show(pageOf: DC_MSG_AUDIO)
        try tap("tab-artifacts", in: tabs)
        #expect((media.viewControllers?.first as? FilesViewController)?.type1 == DC_MSG_AUDIO, "no dot: the page left there")
        try tap("tab-chat", in: tabs)
        #expect(dotted(tabs.view) == [], "every tab opened, every dot out")

        // another session's view, which the row has not seen when the note of it comes
        NotificationCenter.default.removeObserver(tabs, name: Event.messagesChanged, object: nil)
        NotificationCenter.default.removeObserver(tabs, name: Event.chatModified, object: nil)
        came(try sendSessionView(to: chatId))
        #expect(try await dotted(tabs.view, becomes: ["tab-session"]) == ["tab-session"], "the row is worked out before it is asked whose it is")

        // the screens go before the suite removes its account
        navigation.setViewControllers([UIViewController()], animated: false)
        try await Task.sleep(seconds: 1)
    }

    /// The card, once for the device: not with a person, not over a call, and a call does not use it up.
    @Test @MainActor func theCardSaysHelloToTheTabsOnce() async throws {
        let chatId = try chatWithAPerson()
        let before = context.getChatMsgs(chatId: chatId, flags: 0)
        UserDefaults.standard.set(false, forKey: HelloTabs.saidKey)
        defer { UserDefaults.standard.set(true, forKey: HelloTabs.saidKey) }
        func isSaid() -> Bool { UserDefaults.standard.bool(forKey: HelloTabs.saidKey) }

        /// Opens the contact and gives a card two seconds to come.
        func opens(agent: Bool, onCall: Bool, sessionView: Bool = false) async throws -> (ContactTabsViewController, UIWindow, HelloTabsViewController?) {
            let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
            tabs.adjustFacts = { $0.agent = agent; $0.hasSessionView = sessionView }
            tabs.onCall = { onCall }
            let (window, _) = onScreen(tabs)
            for _ in 0..<20 where tabs.presentedViewController == nil {
                try await Task.sleep(seconds: 0.1)
            }
            return (tabs, window, tabs.presentedViewController as? HelloTabsViewController)
        }
        /// The screens go before the suite removes its account.
        func close(_ tabs: ContactTabsViewController, _ window: UIWindow) async throws {
            tabs.navigationController?.setViewControllers([UIViewController()], animated: false)
            window.isHidden = true
            try await Task.sleep(seconds: 0.5)
        }

        for (agent, onCall) in [(false, false), (true, true)] {
            let (tabs, window, card) = try await opens(agent: agent, onCall: onCall)
            #expect(card == nil, "agent \(agent), on a call \(onCall): no card")
            #expect(!isSaid(), "and it is still to come")
            try await close(tabs, window)
        }

        // a chat that holds a Session View and no guide: three tabs of its own
        let (tabs, window, first) = try await opens(agent: false, onCall: false, sessionView: true)
        #expect(!tabs.shows(.guide))
        let card = try #require(first, "the first agent opened: the card")
        #expect(isSaid())
        let said = words(in: card.view)
        #expect(said.contains("Say hello to tabs"))
        #expect(said.contains("Session, Guide and Artifacts are one tap away, in each agent's chat."))
        let shown = buttons(in: card.view).compactMap(\.accessibilityIdentifier)
        #expect(shown == ["tab-chat", "tab-session", "tab-guide", "tab-artifacts", "hello-continue"], "all four tabs in the picture, and one button")
        #expect(tabs.current == .chat && context.getChatMsgs(chatId: chatId, flags: 0) == before, "it changes nothing under it")
        let button = try #require(buttons(in: card.view).last)
        #expect(button.configuration?.title == "Continue")
        button.sendActions(for: .primaryActionTriggered)
        for _ in 0..<30 where tabs.presentedViewController != nil {
            try await Task.sleep(seconds: 0.1)
        }
        #expect(tabs.presentedViewController == nil, "Continue closes it")
        try await close(tabs, window)

        let (again, lastWindow, second) = try await opens(agent: true, onCall: false)
        #expect(second == nil, "never a second time")
        try await close(again, lastWindow)
    }

    /// A Session View as an agent sends one: the small app the tests carry, known by its manifest's name.
    private func sendSessionView(to chatId: Int) throws -> Int {
        let msg = context.newMessage(viewType: DC_MSG_WEBXDC)
        msg.setFile(filepath: try #require(Bundle.module.url(forResource: "session-view", withExtension: "xdc")).path)
        return context.sendMessage(chatId: chatId, message: msg)
    }

    @MainActor private func words(in view: UIView) -> [String] {
        view.subviews.flatMap { sub in (sub as? UILabel)?.text.map { [$0] } ?? words(in: sub) }
    }

    /// The tab's screen in front once it is a web app's, looked for up to five
    /// seconds: the row is worked out again a turn after a message comes.
    @MainActor private func appInFront(of tabs: ContactTabsViewController) async throws -> WebxdcViewController? {
        for _ in 0..<50 where !(front(of: tabs) is WebxdcViewController) {
            try await Task.sleep(seconds: 0.1)
        }
        return front(of: tabs) as? WebxdcViewController
    }

    @Test @MainActor func theSessionTabShowsTheChatsNewestSessionView() async throws {
        try #require(GuideXdc.bundled != nil, "the app under test carries Assets/guide.xdc")
        let chatId = try chatWithAPerson()
        func messages() -> [Int] { context.getChatMsgs(chatId: chatId, flags: 0) }
        let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
        let (window, navigation) = onScreen(tabs)
        defer { window.isHidden = true }
        #expect(row(of: tabs) == ["tab-chat", "tab-artifacts"], "a person has no Session tab")
        #expect(!tabs.shows(.session))

        // an agent whose chat holds no Session View yet (a test cannot give a contact a status)
        tabs.adjustFacts = { $0.agent = true }
        tabs.reloadTabs()
        #expect(row(of: tabs) == ["tab-chat", "tab-session", "tab-guide", "tab-artifacts"], "an agent has all four")
        #expect(tabs.shows(.session))
        let before = messages()
        try tap("tab-session", in: tabs)
        #expect(tabs.current == .session)
        let none = try #require(front(of: tabs) as? NoSessionViewController, "with no Session View in the chat the tab says so")
        #expect(words(in: none.view) == ["No session to show yet."])
        #expect(tabs.view.backgroundColor != .black, "its words stand on the chat's own picture")
        try tap("tab-chat", in: tabs)
        try tap("tab-session", in: tabs)
        try await Task.sleep(seconds: 1)
        #expect(messages() == before, "looking at the Session tab sends nothing")

        // the Session View comes while the tab is in front: the tab shows it, with no hand of the test's
        let first = try sendSessionView(to: chatId)
        #expect(messages().count == before.count + 1)
        weak var firstScreen: WebxdcViewController?
        do {
            let came = try await appInFront(of: tabs)
            let session = try #require(came, "a Session View that comes into the chat takes the tab")
            firstScreen = session
            #expect(session.messageId == first)
            #expect(session.loadsOnce, "it is a tab's page: loaded once, silent and unseen at the back")
            #expect(tabs.current == .session)
            #expect(tabs.view.backgroundColor == ContactTabsRow.ink, "the Session View's tab stands on its page's own ground, not on black")
            tabs.view.setNeedsLayout()
            tabs.view.layoutIfNeeded()
            let rowView = try #require(tabs.view.subviews.first { $0 is ContactTabsRow })
            let boxTop = try #require(tabs.chat.boxTop, "a person who can be written to: the chat's message box stands in Session")
            #expect(boxTop < rowView.frame.minY && boxTop > tabs.view.bounds.midY, "the box is over the row: \(boxTop), row \(rowView.frame.minY)")
            #expect(abs(boxTop - session.view.frame.maxY - 8) < 0.5, "its view ends 8 pt above the message box: \(session.view.frame.maxY) and \(boxTop)")

            // the person's place in the page: a mark a second load would wipe
            #expect(try await loaded(session.webView), "the Session View's page loads")
            #expect(await ask(session.webView, "window.tabsTestMark = 7") == "7")

            // the page can read a reply aloud (here with its volume at 0): that ends when the call screen
            // comes up, whoever rang, and when the tab goes to the back
            let speaks = "window.speechSynthesis.speaking || window.speechSynthesis.pending"
            let read = "var u = new SpeechSynthesisUtterance('one two three four five six seven eight nine ten, and on, and on, and on, to twenty'); u.volume = 0; window.speechSynthesis.speak(u); 1"
            _ = await ask(session.webView, read)
            #expect(try await says(session.webView, speaks, "1") == "1", "in front the page may read aloud")
            // a call with no offer, on a call window of the test's own: its screen is never loaded, so nothing is placed or recorded
            let call = CallViewController(call: DcCall(contextId: context.id, chatId: chatId, uuid: UUID(), direction: .incoming, hasVideoInitially: false))
            let calls = CallWindow(windowScene: try #require(window.windowScene))
            calls.callViewController = call
            calls.showCallUI()
            #expect(!calls.isHidden, "the call screen is up")
            #expect(try await says(session.webView, speaks, "0") == "0", "a call ends the page's read-aloud: it must not read on into it")
            calls.isHidden = true
            window.makeKey()
            // a speech asked for in the same breath as the last one's end is lost with it (measured on 27.3)
            try await Task.sleep(seconds: 1)
            _ = await ask(session.webView, read)
            #expect(try await says(session.webView, speaks, "1") == "1", "after the call the page may read aloud again")
            try tap("tab-chat", in: tabs)
            #expect(try await says(session.webView, speaks, "0") == "0", "at the back its read-aloud has ended")
            #expect(try await says(session.webView, "document.hidden", "1") == "1", "at the back the page says it is hidden")

            // a tap on its bubble in the chat goes to the tab: no second screen
            tabs.chat.showWebxdcViewFor(message: context.getMessage(id: first))
            #expect(tabs.current == .session)
            #expect(front(of: tabs) === session, "Session, Chat, Session: the screen left there")
            #expect(navigation.viewControllers.count == 2, "nothing was pushed over the contact")
            #expect(try await says(session.webView, "document.hidden", "0") == "0")
            #expect(await ask(session.webView, "window.tabsTestMark") == "7", "and the page was not loaded again")

            // its row in Artifacts' list of apps goes to the tab as well
            try tap("tab-artifacts", in: tabs)
            let apps = try appsPage(of: tabs)
            apps.showWebxdcViewFor(message: context.getMessage(id: first))
            #expect(tabs.current == .session)
            #expect(front(of: tabs) === session)
            #expect(navigation.viewControllers.count == 2, "nothing was pushed over the contact")

            // the guide comes into the chat: each app has its own tab, and the session's screen stays
            let guideId = try #require(GuideXdc.findOrSend(in: context, chatId: chatId))
            tabs.reloadTabs()
            #expect(tabs.showInTab(messageId: guideId))
            #expect(tabs.current == .guide)
            #expect((front(of: tabs) as? WebxdcViewController)?.messageId == guideId)
            #expect(tabs.view.backgroundColor == .black, "black stays the guide's")
            #expect(tabs.showInTab(messageId: first))
            #expect(tabs.view.backgroundColor == ContactTabsRow.ink)
            #expect(tabs.current == .session)
            #expect(front(of: tabs) === session, "another app in the chat does not make the session's screen again")
        }

        // a newer Session View takes the tab, and the older one's screen goes
        let second = try sendSessionView(to: chatId)
        tabs.reloadTabs()
        #expect(tabs.current == .session)
        #expect((front(of: tabs) as? WebxdcViewController)?.messageId == second, "the newest Session View is the tab's")
        try await Task.sleep(seconds: 1)
        #expect(firstScreen == nil, "the older one's screen is gone: a copy left alive stays joined")
        #expect(tabs.showInTab(messageId: first) == false, "the older one opens on its own screen, as any other app")
        #expect(tabs.chat.sessionViewForMenu == nil, "where the Session tab is, the chat's menu has no Session View line")
        #expect(ChatViewController(dcContext: context, chatId: chatId).sessionViewForMenu == second, "a chat outside the tabs keeps the line")
        #expect(tabs.current == .session)

        // not an agent, but the chat holds a Session View and the guide: all four stay,
        // from Chat, since the tab in front stays for that alone
        try tap("tab-chat", in: tabs)
        tabs.adjustFacts = nil
        tabs.reloadTabs()
        #expect(row(of: tabs) == ["tab-chat", "tab-session", "tab-guide", "tab-artifacts"], "a chat that holds a Session View keeps its tab")
        try tap("tab-session", in: tabs)

        // the newest deleted: the tab falls back to the one before; both deleted: the words again
        context.deleteMessage(msgId: second)
        tabs.reloadTabs()
        #expect((front(of: tabs) as? WebxdcViewController)?.messageId == first, "with the newest deleted the tab shows the one before")
        context.deleteMessage(msgId: first)
        tabs.reloadTabs()
        #expect(tabs.current == .session)
        #expect(front(of: tabs) is NoSessionViewController, "with none left the tab says so again")
        #expect(tabs.showInTab(messageId: first) == false)
        #expect(row(of: tabs).contains("tab-session"), "the tab in front stays in the row")
        try tap("tab-chat", in: tabs)
        tabs.reloadTabs()
        #expect(row(of: tabs) == ["tab-chat", "tab-guide", "tab-artifacts"], "and goes once it is left: a person has no Session tab")

        // a group that holds a Session View has no Session tab: its app opens on its own screen, from the menu too
        let group = context.createGroupChat(name: "Three of us")
        let inGroup = try sendSessionView(to: group)
        let groupTabs = ContactTabsViewController(dcContext: context, chatId: group)
        navigation.pushViewController(groupTabs, animated: false)
        groupTabs.loadViewIfNeeded()
        #expect(SessionViewXdc.find(in: context, chatId: group) == inGroup)
        #expect(row(of: groupTabs) == ["tab-chat", "tab-artifacts"], "a group has no Session tab")
        #expect(!groupTabs.shows(.session))
        #expect(groupTabs.chat.sessionViewForMenu == inGroup, "so the chat's menu keeps its Session View line there")
        #expect(groupTabs.showInTab(messageId: inGroup) == false)
        #expect(groupTabs.current == .chat)

        // the screens go before the suite removes its account
        navigation.setViewControllers([UIViewController()], animated: false)
        try await Task.sleep(seconds: 1)
    }

    @Test @MainActor func aLinkToTheGuideOfTheContactOnTopStaysOnThatScreen() async throws {
        try #require(GuideXdc.bundled != nil, "the app under test carries Assets/guide.xdc")
        let chatId = try chatWithAPerson()
        let coordinator = try #require((UIApplication.shared.delegate as? AppDelegate)?.appCoordinator)
        let navigation = coordinator.navigationController
        let was = navigation.viewControllers
        let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
        navigation.pushViewController(tabs, animated: false)
        tabs.loadViewIfNeeded()
        let guideId = try #require(GuideXdc.findOrSend(in: context, chatId: chatId))
        tabs.reloadTabs()
        try tap("tab-guide", in: tabs)
        let guide = try #require(front(of: tabs) as? WebxdcViewController)
        try tap("tab-chat", in: tabs)

        // the widget's and the Live Activity's link, while the guide's contact is the screen on top
        let link = try #require(URL(string: "dev.voicemode.app.deeplink://webxdc?accountId=\(context.id)&chatId=\(chatId)&msgId=\(guideId)"))
        #expect(coordinator.handleDeepLinkURL(link))
        #expect(navigation.viewControllers.last === tabs, "the contact's screen is the one that was there, not a new one")
        #expect(tabs.current == .guide, "with its Guide tab in front")
        #expect(front(of: tabs) === guide, "and the guide's screen left there")

        navigation.setViewControllers(was, animated: false)
        try await Task.sleep(seconds: 1)
    }

    @Test @MainActor func artifactsCarriesItsOwnSwitchInsideTheTabs() async throws {
        let chatId = try chatWithAPerson()
        let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
        let (window, navigation) = onScreen(tabs)
        defer { window.isHidden = true }
        let before = context.getChatMsgs(chatId: chatId, flags: 0)

        try tap("tab-artifacts", in: tabs)
        let media = try #require(front(of: tabs) as? AllMediaViewController, "Artifacts is the chat's media screen")
        let ownSwitch = try #require(media.view.subviews.compactMap { $0 as? UISegmentedControl }.first, "its switch sits in its own view")
        #expect((0..<ownSwitch.numberOfSegments).map { ownSwitch.titleForSegment(at: $0) } == ["Gallery", "Audio", "Files", "Apps"])
        #expect(ownSwitch.selectedSegmentIndex == 0)
        #expect(!(tabs.navigationItem.titleView is UISegmentedControl), "the header stays the chat's")
        #expect(tabs.navigationItem.titleView === tabs.chat.navigationItem.titleView)
        let gallery = try #require(media.viewControllers?.first as? GalleryViewController, "it opens on Gallery")
        #expect(gallery.view.backgroundColor == .clear, "its lists stand on the chat's own picture")
        try await Task.sleep(seconds: 0.5)
        #expect(words(in: gallery.view) == [String.localized("tab_gallery_empty_hint")], "an empty Gallery says so, and stays the page")

        /// The list of the page in front: under the switch, cut off there, in its place from side to side.
        func listInItsPlace(_ name: String) throws {
            tabs.view.setNeedsLayout()
            tabs.view.layoutIfNeeded()
            media.view.layoutIfNeeded()
            let page = try #require(media.viewControllers?.first)
            let list = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first, "\(name) has a list")
            let frame = page.view.convert(list.frame, to: media.view)
            // the switch's own line: its frame reaches a point lower than what layout places
            let switchEnd = ownSwitch.alignmentRect(forFrame: ownSwitch.frame).maxY
            #expect(abs(frame.minY - switchEnd - 8) < 0.5, "\(name)'s list starts 8 pt under the switch: \(frame.minY) and \(switchEnd), its frame to \(ownSwitch.frame.maxY)")
            #expect(list.clipsToBounds, "\(name)'s list is cut off at its top: nothing passes behind the switch")
            #expect(abs(list.safeAreaInsets.top) < 0.5, "\(name)'s rows begin at the list's own top, not a header's height lower: \(list.safeAreaInsets.top)")
            #expect(abs(frame.minX) < 0.5 && abs(frame.width - media.view.bounds.width) < 0.5, "\(name)'s list stands in its place from side to side: \(frame)")
            let oldPin = page.view.constraints.contains {
                $0.firstItem === list && $0.firstAttribute == .top && $0.secondItem === page.view && $0.secondAttribute == .top
            }
            #expect(!oldPin, "\(name)'s list is no longer pinned to the page's top as well")
            #expect(page.view.backgroundColor == .clear && list.backgroundColor == .clear, "\(name) stands on the chat's own picture")
        }
        try await Task.sleep(seconds: 0.5) // the header's height reaches a new tab's safe area a moment after it is shown
        try listInItsPlace("Gallery")
        for (index, name, type) in [(1, "Audio", DC_MSG_AUDIO), (2, "Files", DC_MSG_FILE), (3, "Apps", DC_MSG_WEBXDC)] {
            ownSwitch.selectedSegmentIndex = index
            ownSwitch.sendActions(for: .valueChanged)
            try await Task.sleep(seconds: 1)
            let files = try #require(media.viewControllers?.first as? FilesViewController, "its switch turns the page to \(name)")
            #expect(files.type1 == type && files.clearGround)
            try listInItsPlace(name)
        }
        // it was left on Apps: while the contact is open, Artifacts comes back to that page
        try tap("tab-chat", in: tabs)
        try tap("tab-artifacts", in: tabs)
        #expect((media.viewControllers?.first as? FilesViewController)?.type1 == DC_MSG_WEBXDC && ownSwitch.selectedSegmentIndex == 3, "the page left there")
        #expect(context.getChatMsgs(chatId: chatId, flags: 0) == before, "looking at Artifacts sends nothing")
        tabs.view.setNeedsLayout()
        tabs.view.layoutIfNeeded()
        #expect(media.view.frame == tabs.view.bounds, "Artifacts keeps the whole screen, the row over its foot")
        #expect(media.additionalSafeAreaInsets.bottom > ContactTabsRow.height, "and its lists end above the row")

        // outside the tabs the switch is the header's, as it was
        let plain = AllMediaViewController(dcContext: context, chatId: chatId)
        plain.loadViewIfNeeded()
        #expect(plain.navigationItem.titleView is UISegmentedControl)
        #expect(plain.view.subviews.compactMap { $0 as? UISegmentedControl }.isEmpty)
        #expect(plain.viewControllers?.first is GalleryViewController, "the old page has the same order, and opens on Gallery too")
        #expect((plain.navigationItem.titleView as? UISegmentedControl)?.titleForSegment(at: 3) == "Apps")
        plain.show(pageOf: DC_MSG_FILE)
        #expect((plain.viewControllers?.first as? FilesViewController)?.clearGround == false)
        // told its page before it is shown, it opens there
        let unopened = AllMediaViewController(dcContext: context, chatId: chatId)
        unopened.show(pageOf: DC_MSG_VOICE)
        unopened.loadViewIfNeeded()
        #expect((unopened.viewControllers?.first as? FilesViewController)?.type1 == DC_MSG_AUDIO)
        #expect((unopened.navigationItem.titleView as? UISegmentedControl)?.selectedSegmentIndex == 1)

        navigation.setViewControllers([UIViewController()], animated: false)
        try await Task.sleep(seconds: 1)
    }
}
