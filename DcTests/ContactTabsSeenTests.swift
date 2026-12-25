import Testing
import UIKit
@testable import DcCore
@testable import deltachat_ios

/// Inside a contact's tabs a message is marked read only while the Chat tab
/// is in front. In `DcTests`, whose account is the selected one: the app
/// passes on the core's events for that account alone.
extension DcTests {
    /// The tabs that show a gold dot, left to right.
    @MainActor func dotted(_ view: UIView) -> [String] {
        view.subviews.flatMap { sub -> [String] in
            guard let tab = sub.accessibilityIdentifier, tab.hasPrefix("tab-") else { return dotted(sub) }
            return sub.subviews.contains { $0.accessibilityIdentifier == "dot" && $0.alpha > 0 } ? [tab] : []
        }
    }

    /// The same, asked until they are `wanted` or three seconds are up: a dot comes a turn after its news.
    @MainActor func dotted(_ view: UIView, becomes wanted: [String]) async throws -> [String] {
        for _ in 0..<30 where dotted(view) != wanted {
            try await Task.sleep(seconds: 0.1)
        }
        return dotted(view)
    }

    @Test @MainActor func aMessageIsReadOnlyWhileTheChatTabIsInFront() async throws {
        func arrives(_ text: String) -> Int {
            let msg = context.newMessage(viewType: DC_MSG_TEXT)
            msg.text = text
            return context.addDeviceMessage(label: nil, msg: msg)
        }
        func isRead(_ id: Int) -> Bool { context.getMessage(id: id).state == DC_STATE_IN_SEEN }
        func isNew(_ id: Int) -> Bool { context.getMessage(id: id).state == DC_STATE_IN_FRESH }
        /// The mark is written on another queue: look for up to five seconds.
        func getsRead(_ id: Int) async throws -> Bool {
            for _ in 0..<50 where !isRead(id) {
                try await Task.sleep(seconds: 0.1)
            }
            return isRead(id)
        }

        let before = arrives("Before the chat is opened")
        #expect(!isRead(before))

        let scene = (UIApplication.shared.delegate as? AppDelegate)?.window?.windowScene
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow()
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let tabs = ContactTabsViewController(dcContext: context, chatId: context.getMessage(id: before).chatId)
        navigation.pushViewController(tabs, animated: false)
        #expect(tabs.current == .chat)
        #expect(try await getsRead(before), "opening the chat reads what is in it")

        let inFront = arrives("While the chat is in front")
        #expect(try await getsRead(inFront), "a message that comes into the open chat is read")
        #expect(dotted(tabs.view) == [], "and no tab has a dot for it")

        tabs.select(.artifacts)
        #expect(tabs.current == .artifacts)
        let behind = arrives("While Artifacts is in front")
        try await Task.sleep(seconds: 1)
        #expect(isNew(behind), "a message that comes while another tab is in front is not read")
        #expect(dotted(tabs.view) == ["tab-chat"], "and Chat has a dot for it")

        // another screen over the contact and back, as after a look at the profile:
        // the chat did not appear, so it counts nothing as noticed either
        navigation.pushViewController(UIViewController(), animated: false)
        try await Task.sleep(seconds: 1)
        navigation.popViewController(animated: false)
        try await Task.sleep(seconds: 1)
        #expect(tabs.current == .artifacts)
        #expect(isNew(behind), "coming back to the contact on another tab leaves it new")

        tabs.select(.chat)
        #expect(dotted(tabs.view) == [], "opening Chat puts its dot out at once")
        #expect(try await getsRead(behind), "coming back to Chat reads it")
        tabs.select(.artifacts)
        #expect(try await dotted(tabs.view, becomes: []) == [], "and it stays out")
        tabs.select(.chat)

        // the screen goes before the suite removes its account: a chat left
        // alive asks the core about an account that is gone
        navigation.setViewControllers([UIViewController()], animated: false)
        try await Task.sleep(seconds: 1)
    }
}
