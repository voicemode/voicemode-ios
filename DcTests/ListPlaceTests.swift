import Testing
import UIKit
@testable import deltachat_ios

/// The list's place under the message box. In `DcTests`, whose account is the selected one.
extension DcTests {
    /// The message box may need a few layouts to find its height, with the keyboard on its way back after an
    /// alert. When every layout moved the list to the height of that moment, the list's move asked for the
    /// next layout, and the app hung for good: a chat with tabs, the keyboard up, the camera not allowed.
    @Test @MainActor func aLayoutAloneDoesNotMoveTheList() async throws {
        let tabs = ContactTabsViewController(dcContext: context, chatId: try chatWithAPerson())
        let scene = (UIApplication.shared.delegate as? AppDelegate)?.window?.windowScene
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow()
        window.rootViewController = UINavigationController(rootViewController: tabs)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(seconds: 0.5)
        let list = try #require(tabs.chat.messagesList as? UITableView)
        list.contentInset.bottom = 500
        tabs.chat.view.setNeedsLayout()
        tabs.chat.view.layoutIfNeeded()
        #expect(list.contentInset.bottom == 500)
    }
}
