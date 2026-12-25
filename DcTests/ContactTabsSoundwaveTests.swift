import Testing
import UIKit
@testable import DcCore
@testable import deltachat_ios

/// The soundwave, the one call button of a contact's tabs: in the message box,
/// which stands in Chat and in Session, grey while there is something to send, and
/// deaf for a second each time it comes, turns gold or moves with the keyboard, and
/// after a send. Guide and Artifacts have none. The real container on a window, with a clock
/// the test moves; a ring is counted, never placed.
extension DcTests {
    /// A one-to-one chat that can be called: the second account, by its own card.
    private func chatThatCanBeCalled() throws -> Int {
        let card = FileManager.default.temporaryDirectory.appendingPathComponent("soundwave-\(UUID().uuidString).vcf")
        try #require(secondaryContext.makeVCard(contactIds: [Int(DC_CONTACT_ID_SELF)])).write(to: card)
        defer { try? FileManager.default.removeItem(at: card) }
        let contact = try #require(context.importVcard(path: card.path)?.first)
        #expect(DcAccounts.shared.select(id: context.id))
        return context.createChatByContactId(contactId: contact)
    }

    /// A screen on a window of its own, as the list pushes it.
    @MainActor private func onAWindow(_ screen: UIViewController) -> UIWindow {
        let scene = (UIApplication.shared.delegate as? AppDelegate)?.window?.windowScene
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow()
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        navigation.pushViewController(screen, animated: false)
        return window
    }

    @MainActor private func everyView(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { everyView(in: $0) }
    }

    /// Whether the person can see this view: in the window, and neither it nor anything it sits in hidden.
    @MainActor private func canBeSeen(_ view: UIView) -> Bool {
        guard view.window != nil else { return false }
        var here: UIView? = view
        while let now = here {
            if now.isHidden || now.alpha < 0.01 { return false }
            here = now.superview
        }
        return true
    }

    /// The soundwaves the person can see: the message box's, and any other, of which there must be none.
    @MainActor private func soundwaves(of tabs: ContactTabsViewController) -> (inBox: [SoundwaveButton], elsewhere: [SoundwaveButton]) {
        let seen = everyView(in: tabs.view).compactMap { $0 as? SoundwaveButton }.filter { canBeSeen($0) }
        return (seen.filter { $0.isDescendant(of: tabs.chat.view) }, seen.filter { !$0.isDescendant(of: tabs.chat.view) })
    }

    /// The message box's soundwave, waited for: the box is drawn a moment after its facts change.
    @MainActor private func boxSoundwave(of tabs: ContactTabsViewController, there: Bool = true) async throws -> SoundwaveButton? {
        for _ in 0..<30 where soundwaves(of: tabs).inBox.isEmpty == there {
            try await Task.sleep(seconds: 0.1)
        }
        return soundwaves(of: tabs).inBox.first
    }

    @MainActor private func tabButton(_ tab: String, in tabs: ContactTabsViewController) throws -> UIButton {
        try #require(everyView(in: tabs.view).compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "tab-\(tab)" }, "no tab \(tab)")
    }

    @MainActor private func rowView(of tabs: ContactTabsViewController) throws -> ContactTabsRow {
        try #require(tabs.view.subviews.compactMap { $0 as? ContactTabsRow }.first)
    }

    /// The keyboard comes up over the lower part of the contact's screen, or goes.
    @MainActor private func keyboard(up: Bool, over tabs: ContactTabsViewController, height: CGFloat = 300) {
        let screen = tabs.view.convert(tabs.view.bounds, to: nil)
        let keys = CGRect(x: screen.minX, y: screen.maxY - height, width: screen.width, height: height)
        NotificationCenter.default.post(
            name: up ? UIResponder.keyboardWillChangeFrameNotification : UIResponder.keyboardWillHideNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keys), UIResponder.keyboardAnimationDurationUserInfoKey: 0.0])
    }

    @Test @MainActor func theSoundwaveMovesWithTheTabAndRingsOnlyWhenMeant() async throws {
        let chatId = try chatThatCanBeCalled()
        let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
        var now: TimeInterval = 1000
        var rung = 0
        tabs.clock = { now }
        tabs.onRing = { rung += 1 }
        tabs.adjustFacts = { $0.agent = true } // more than two tabs: the row fills the screen's width
        let window = onAWindow(tabs)
        defer { window.isHidden = true }
        try await Task.sleep(seconds: 0.5)
        let row = try rowView(of: tabs)
        func layOut() {
            tabs.view.setNeedsLayout()
            tabs.view.layoutIfNeeded()
        }
        /// A tap on this soundwave, and whether it rang.
        func rings(_ button: SoundwaveButton) -> Bool {
            let was = rung
            button.sendActions(for: .primaryActionTriggered)
            return rung == was + 1
        }
        /// A tap after the dead second is over, which must ring: the known-bad row of each case.
        func ringsLater(_ button: SoundwaveButton) -> Bool {
            now += 0.6
            return rings(button)
        }

        // In Chat, the box empty: beside the microphone, and none at the row's end
        #expect(tabs.chat.callable, "a person with a key can be called")
        #expect(tabs.soundwavePlace == .inputBar)
        let first = try await boxSoundwave(of: tabs)
        let inBox = try #require(first, "an empty message box has the soundwave")
        #expect(soundwaves(of: tabs).elsewhere.isEmpty, "and the row's end has none in Chat")
        let headerButtons = tabs.chat.navigationItem.rightBarButtonItems?.count ?? 0
        #expect(headerButtons == 1, "the phone has left the header: \(headerButtons) buttons")
        #expect(inBox.configuration?.baseBackgroundColor == DcColors.primary && inBox.configuration?.baseForegroundColor == ContactTabsRow.ink, "gold, its sign dark")
        #expect(inBox.menu?.children.count == 3 && !inBox.showsMenuAsPrimaryAction, "a long press offers audio, video and the play button; a tap does not open that")
        layOut()
        #expect(abs(row.frame.maxX - (tabs.view.bounds.maxX - 14)) < 0.5, "in Chat the row runs to 14 pt from the screen's edge: \(row.frame)")

        // the dead second at a new place
        now += 0.9
        #expect(!rings(inBox), "a tap in the first second after the soundwave came rings nobody")
        now += 0.2
        #expect(rings(inBox), "a tap after it rings")

        // a double tap on the soundwave itself places one call
        now += 0.3
        #expect(!rings(inBox), "the second tap of a double tap on the soundwave rings nobody")
        #expect(ringsLater(inBox) == false, "nor a third within the second") // 0.9 s after the ring
        now += 0.2
        #expect(rings(inBox), "a second after the ring it rings again")

        // words in the box: the same button in the same place, grey and deaf
        func field() throws -> CGRect {
            layOut()
            let text = try #require(everyView(in: tabs.chat.view).compactMap { $0 as? UITextView }.first { canBeSeen($0) }, "no field")
            return text.convert(text.bounds, to: tabs.view)
        }
        func place(_ button: SoundwaveButton) -> CGRect { button.convert(button.bounds, to: tabs.view) }
        func isGold(_ button: SoundwaveButton) -> Bool {
            button.isEnabled && button.isContextMenuInteractionEnabled && button.configuration?.baseBackgroundColor == DcColors.primary
        }
        now += 10
        let fieldEmpty = try field(), goldPlace = place(inBox)
        #expect(isGold(inBox))
        tabs.chat.draft.text = "Hi"
        try await Task.sleep(seconds: 0.3)
        #expect(tabs.soundwavePlace == .grey, "with words typed the soundwave stays")
        #expect(soundwaves(of: tabs).inBox == [inBox], "the very same button")
        let fieldWithWords = try field()
        #expect(abs(fieldWithWords.maxX - fieldEmpty.maxX) < 0.5 && abs(fieldWithWords.minX - fieldEmpty.minX) < 0.5, "the field keeps its width: \(fieldWithWords), \(fieldEmpty)")
        #expect(place(inBox) == goldPlace, "and the button its place: \(place(inBox)), \(goldPlace)")
        #expect(!inBox.isEnabled && !inBox.isContextMenuInteractionEnabled, "grey: no tap, no long press, and VoiceOver says dimmed")
        #expect(inBox.configuration?.baseBackgroundColor == nil && inBox.configuration?.imageColorTransformer?(.red) == SoundwaveButton.dim, "its bars a dim grey, no gold")
        now += 10
        let before = rung
        tabs.soundwaveTapped()
        #expect(rung == before, "and should a tap come through, nobody is rung")

        // the box emptied: gold in its place, deaf for a second
        tabs.chat.draft.text = ""
        try await Task.sleep(seconds: 0.3)
        #expect(tabs.soundwavePlace == .inputBar)
        #expect(soundwaves(of: tabs).inBox == [inBox] && isGold(inBox) && place(inBox) == goldPlace, "the box is empty again: the soundwave is gold")
        now += 0.5
        #expect(!rings(inBox), "a tap in the first second after it turned gold rings nobody")
        #expect(ringsLater(inBox))

        // an old message in the box to be edited: no soundwave, words or none
        now += 10
        tabs.chat.draft.sendEditRequestForMsg = context.newMessage(viewType: DC_MSG_TEXT)
        try await Task.sleep(seconds: 0.3)
        let whileEditing = try await boxSoundwave(of: tabs, there: false)
        #expect(tabs.soundwavePlace == .none && whileEditing == nil, "while a message is edited there is no soundwave")
        tabs.chat.draft.sendEditRequestForMsg = nil
        try await Task.sleep(seconds: 0.3)
        let again = try await boxSoundwave(of: tabs)
        let back = try #require(again, "the edit is over: the soundwave is back")
        #expect(isGold(back))
        now += 0.5
        #expect(!rings(back), "a tap in the first second after it came back rings nobody")
        #expect(ringsLater(back))

        // a send: the soundwave and the microphone, which comes back where Send was, are deaf for a second
        now += 10
        tabs.chat.showSentMessage()
        #expect(tabs.soundwavePlace == .inputBar)
        now += 0.5
        #expect(!rings(back), "a tap in the second after a send rings nobody")
        tabs.chat.microphoneTapped()
        #expect(tabs.navigationController?.presentedViewController == nil, "and a tap on the microphone opens no recorder")
        #expect(ringsLater(back))
        tabs.chat.microphoneTapped()
        let recorder = try #require(tabs.navigationController?.presentedViewController as? UINavigationController, "a second after the send it does")
        #expect(recorder.viewControllers.first is AudioRecorderController)
        tabs.navigationController?.dismiss(animated: false, completion: nil)
        try await Task.sleep(seconds: 0.5)

        // the keyboard moves the box: the soundwave stays in it, gold, and deaf for a second each time
        now += 10
        keyboard(up: true, over: tabs)
        #expect(tabs.soundwavePlace == .inputBar, "keyboard up, the box empty: the soundwave is there")
        #expect(soundwaves(of: tabs).inBox == [back] && isGold(back))
        now += 0.5
        #expect(!rings(back), "a tap in the second in which the box moves rings nobody")
        #expect(ringsLater(back), "after it a tap rings, the keyboard still up")
        now += 10
        keyboard(up: true, over: tabs, height: 340) // another keyboard, higher
        now += 0.5
        #expect(!rings(back), "nor while the box moves from one keyboard's height to another's")
        #expect(ringsLater(back))
        now += 10
        keyboard(up: true, over: tabs, height: 340)
        #expect(rings(back), "a keyboard that stays where it is starts no dead second")
        tabs.chat.draft.text = "Hi"
        try await Task.sleep(seconds: 0.3)
        #expect(tabs.soundwavePlace == .grey && !back.isEnabled, "with words it is grey, the keyboard up too")
        tabs.chat.draft.text = ""
        try await Task.sleep(seconds: 0.3)
        now += 10
        keyboard(up: false, over: tabs)
        #expect(tabs.soundwavePlace == .inputBar && soundwaves(of: tabs).inBox == [back])
        now += 0.5
        #expect(!rings(back), "and deaf as the box goes down")
        #expect(ringsLater(back))

        // Artifacts and Guide: no message box, no soundwave, and the row has not moved
        layOut()
        let rowInChat = row.frame
        now += 10
        try tabButton("artifacts", in: tabs).sendActions(for: .primaryActionTriggered)
        layOut()
        #expect(tabs.soundwavePlace == .none)
        #expect(soundwaves(of: tabs).inBox.isEmpty && soundwaves(of: tabs).elsewhere.isEmpty, "Artifacts has no soundwave at all")
        #expect(row.frame == rowInChat, "the row is where it was in Chat: \(row.frame), \(rowInChat)")
        #expect(!tabs.showsItsMessages, "and a message that comes now gets its banner")
        let inArtifacts = rung
        now += 5
        tabs.soundwaveTapped()
        #expect(rung == inArtifacts, "nothing rings from a tab that has no box")
        try tabButton("guide", in: tabs).sendActions(for: .primaryActionTriggered)
        layOut()
        #expect(tabs.soundwavePlace == .none && soundwaves(of: tabs).inBox.isEmpty && soundwaves(of: tabs).elsewhere.isEmpty, "nor has Guide one")
        #expect(row.frame == rowInChat, "nor does the row move in Guide: \(row.frame)")

        // Session: the chat's own box with its soundwave. From Guide that is a new place: deaf for a second
        now += 10
        try tabButton("session", in: tabs).sendActions(for: .primaryActionTriggered)
        layOut()
        #expect(tabs.current == .session && tabs.soundwavePlace == .inputBar)
        #expect(row.frame == rowInChat, "nor in Session: \(row.frame)")
        #expect(!tabs.showsItsMessages, "with no Session View yet nothing there shows the agent's words: the banner comes")
        let third = try await boxSoundwave(of: tabs)
        let inSession = try #require(third, "in Session the box has its soundwave")
        #expect(soundwaves(of: tabs).elsewhere.isEmpty)
        now += 0.5
        #expect(!rings(inSession), "a tap in the first second after it came rings nobody")
        #expect(ringsLater(inSession))

        // Session to Chat and back is the same box in the same place: no dead second
        now += 10
        try tabButton("chat", in: tabs).sendActions(for: .primaryActionTriggered)
        layOut()
        #expect(tabs.soundwavePlace == .inputBar && tabs.showsItsMessages)
        now += 0.1
        let fourth = try await boxSoundwave(of: tabs)
        let backInChat = try #require(fourth)
        #expect(rings(backInChat), "from Session to Chat the soundwave stays where it is, and rings")
        now += 10
        try tabButton("session", in: tabs).sendActions(for: .primaryActionTriggered)
        now += 0.1
        let fifth = try await boxSoundwave(of: tabs)
        let backInSession = try #require(fifth)
        #expect(rings(backInSession), "and from Chat to Session")

        // the keyboard takes the row in Session as in Chat, and leaves the soundwave
        now += 10
        keyboard(up: true, over: tabs)
        #expect(row.alpha == 0 && tabs.soundwavePlace == .inputBar, "with the keyboard up the row is gone, and the soundwave is not")
        now += 2
        #expect(rings(backInSession), "it rings from Session with the keyboard up")
        now += 10
        keyboard(up: false, over: tabs)
        layOut()
        #expect(row.alpha == 1 && tabs.soundwavePlace == .inputBar && row.frame == rowInChat, "and back with it: \(row.frame)")
        let sixth = try await boxSoundwave(of: tabs)
        let afterKeysInSession = try #require(sixth)
        now += 0.5
        #expect(!rings(afterKeysInSession), "deaf for a second as the box goes down")
        #expect(ringsLater(afterKeysInSession))

        // back in Chat
        now += 10
        try tabButton("chat", in: tabs).sendActions(for: .primaryActionTriggered)
        layOut()
        #expect(tabs.soundwavePlace == .inputBar && soundwaves(of: tabs).elsewhere.isEmpty)
        #expect(abs(row.frame.maxX - (tabs.view.bounds.maxX - 14)) < 0.5, "and the row has the width it always had: \(row.frame)")
        let found = try await boxSoundwave(of: tabs)
        let home = try #require(found, "back in Chat the box has its soundwave")
        let edge = home.convert(home.bounds, to: tabs.view).maxX
        #expect(abs(edge - row.frame.maxX) < 1, "the soundwave's right edge is the row's: \(edge), \(row.frame.maxX)")

        // a person's two tabs stand in the middle, in both of them
        tabs.adjustFacts = nil
        tabs.reloadTabs()
        layOut()
        let two = row.frame
        #expect(abs(two.width - 210) < 0.5 && abs(two.midX - tabs.view.bounds.midX) < 0.5, "two tabs keep their place in the middle: \(two)")
        try tabButton("artifacts", in: tabs).sendActions(for: .primaryActionTriggered)
        layOut()
        #expect(row.frame == two && soundwaves(of: tabs).elsewhere.isEmpty, "and stay there in Artifacts, with no soundwave beside them: \(row.frame)")

        // the capsule's line
        let glass = try #require(row.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        #expect(glass.layer.borderWidth == 1 && glass.layer.borderColor == UIColor.white.withAlphaComponent(0.14).cgColor, "the row's capsule has a 1 pt line, white at 14 percent")

        // outside the tabs the chat keeps its phone in the header, and its box has no soundwave
        let plain = ChatViewController(dcContext: context, chatId: chatId)
        let plainWindow = onAWindow(plain)
        defer { plainWindow.isHidden = true }
        try await Task.sleep(seconds: 0.5)
        let plainButtons = plain.navigationItem.rightBarButtonItems?.count ?? 0
        #expect(plain.callable && plainButtons == 2, "a chat outside the tabs has its phone: \(plainButtons) buttons")
        #expect(!plain.draft.soundwave && everyView(in: plain.view).compactMap { $0 as? SoundwaveButton }.isEmpty, "and no soundwave")
    }

    @Test @MainActor func aChatThatCannotBeCalledHasNoSoundwave() async throws {
        var rung = 0
        func tabsWithoutOne(_ chatId: Int, _ why: String) async throws {
            let tabs = ContactTabsViewController(dcContext: context, chatId: chatId)
            tabs.onRing = { rung += 1 }
            tabs.clock = { 5000 }
            let window = onAWindow(tabs)
            defer { window.isHidden = true }
            try await Task.sleep(seconds: 0.5)
            #expect(!tabs.chat.callable && tabs.soundwavePlace == .none, "\(why): not to be called")
            #expect(soundwaves(of: tabs).inBox.isEmpty && soundwaves(of: tabs).elsewhere.isEmpty, "\(why): no soundwave in Chat")
            try tabButton("artifacts", in: tabs).sendActions(for: .primaryActionTriggered)
            tabs.view.layoutIfNeeded()
            #expect(tabs.soundwavePlace == .none && soundwaves(of: tabs).elsewhere.isEmpty, "\(why): none at the row's end")
            tabs.soundwaveTapped()
            #expect(rung == 0, "\(why): nothing rings")
        }
        #expect(DcAccounts.shared.select(id: context.id))
        try await tabsWithoutOne(context.createChatByContactId(contactId: Int(DC_CONTACT_ID_SELF)), "Saved Messages")
        let stranger = context.createContact(name: "No Key", email: "nokey-\(UUID().uuidString.prefix(8))@example.org")
        try await tabsWithoutOne(context.createChatByContactId(contactId: stranger), "a contact with no key")
    }
}
