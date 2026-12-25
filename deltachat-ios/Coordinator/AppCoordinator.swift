import UIKit
import Photos
import MobileCoreServices
import DcCore

// MARK: - AppCoordinator
class AppCoordinator: NSObject {

    private var window: UIWindow
    private let dcAccounts: DcAccounts

    // MARK: - login view handling
    private lazy var loginNavController: UINavigationController = {
        let nav = UINavigationController() // we change the root, therefore do not set on implicit creation
        return nav
    }()

    // MARK: - main view handling
    lazy var navigationController = UINavigationController(rootViewController: createChatListViewController())

    private func createChatListViewController() -> ChatListViewController {
        return ChatListViewController(dcContext: dcAccounts.getSelected(), dcAccounts: dcAccounts, isArchive: false)
    }

    // MARK: - misc
    init(window: UIWindow, dcAccounts: DcAccounts) {
        self.window = window
        self.dcAccounts = dcAccounts
        super.init()
        initializeRootController()
    }

    /// fm: this chat's screen, when it is the one on top.
    private func tabsOnTop(chatId: Int) -> ContactTabsViewController? {
        guard let tabs = navigationController.viewControllers.last as? ContactTabsViewController, tabs.chatId == chatId else { return nil }
        return tabs
    }

    /// Whether this message is before the person's eyes: its chat's screen is on top, and the tab in front shows it.
    /// A message that comes while the person looks at the chat's guide still gets its banner and its sound.
    /// Each profile counts its chats from the same numbers, so the profile must be the one in front.
    func isShowing(_ messageId: Int?, chatId: Int, accountId: Int) -> Bool {
        dcAccounts.getSelected().id == accountId && tabsOnTop(chatId: chatId)?.shows(messageId: messageId) == true
    }

    /// fm: brings this chat's messages to the front when its screen is on top already.
    /// False when it is not on top: then nothing was done.
    @discardableResult
    func bringChatToFront(chatId: Int) -> Bool {
        guard let tabs = tabsOnTop(chatId: chatId) else { return false }
        tabs.select(.chat)
        return true
    }

    /// fm: a tapped notification: its message, wherever it lives. An app with a tab of its own (the guide, the
    /// newest Session View) comes up in that tab; any other message is scrolled to in the Chat tab.
    /// A contact that is open already stays as it is, with no second screen.
    func showMessage(_ msgId: Int?, chatId: Int) {
        // its own tab first, not by way of Chat: Chat in front, for a moment only, marks its messages read
        if let msgId, tabsOnTop(chatId: chatId)?.showInTab(messageId: msgId) == true { return }
        if !bringChatToFront(chatId: chatId) {
            showChat(chatId: chatId, msgId: msgId, animated: false, clearViewControllerStack: true)
        } else if let msgId {
            tabsOnTop(chatId: chatId)?.chat.scrollToMessage(msgId: msgId)
        }
        if let msgId {
            tabsOnTop(chatId: chatId)?.showInTab(messageId: msgId)
        }
    }

    func showChat(chatId: Int, msgId: Int? = nil, openHighlightedMsg: Bool = false, animated: Bool = true, clearViewControllerStack: Bool = false) {
        let rootController = navigationController
        if let chatListViewController = rootController.viewControllers.first as? ChatListViewController {
            chatListViewController.setLongTapEditing(false)
            if let msgId, openHighlightedMsg {
                let dcContext = dcAccounts.getSelected()
                let chatViewController = ContactTabsViewController(dcContext: dcContext, chatId: chatId, highlightedMsg: msgId)
                if chatViewController.showInTab(messageId: msgId) {
                    // fm: the app is one of the contact's tabs: it opens there, with no second screen
                    rootController.setViewControllers([chatListViewController, chatViewController], animated: animated)
                    return
                }
                let (webxdcVC, pushAnimation) = WebxdcViewController.for(dcContext: dcContext, messageId: msgId)
                let controllers: [UIViewController] = [chatListViewController, chatViewController, webxdcVC]
                rootController.setViewControllers(controllers, withAnimation: pushAnimation)
            } else {
                if clearViewControllerStack {
                    rootController.popToRootViewController(animated: false)
                }
                chatListViewController.showChat(chatId: chatId, highlightedMsg: msgId, animated: animated)
            }
        }
    }

    @discardableResult
    func handleDeepLinkURL(_ url: URL) -> Bool {
        if FmInvite.isOurs(url.absoluteString) { // fm: the invite page's button
            handleQRCode(url.absoluteString)
            return true
        } else if url.absoluteString.starts(with: "dev.voicemode.app.deeplink://webxdc?") {
            return handleWebxdcDeeplink(url: url)
        } else if url.absoluteString.starts(with: "dev.voicemode.app.deeplink://chat?") {
            return handleOpenChatDeeplink(url: url)
        } else if url.absoluteString.starts(with: "dev.voicemode.app.deeplink://share?") {
            return handleShareDeeplink(url: url)
        } else {
            return false
        }
    }

    private func handleWebxdcDeeplink(url: URL) -> Bool {

        guard let parameters = url.queryParameters else {
            logger.error("Missing parameters in URL \(url)")
            return false
        }

        let accountId = parameters["accountId"].map(Int32.init)?.map(Int.init) ?? -1
        let chatId = parameters["chatId"].map(Int32.init)?.map(Int.init) ?? -1
        let messageId = parameters["msgId"].map(Int32.init)?.map(Int.init) ?? -1

        if !"\(url)".starts(with: "dev.voicemode.app.deeplink://webxdc?") ||
           messageId == -1 ||
           chatId == -1 ||
           accountId == -1 {
            return false
        }

        if dcAccounts.getSelected().id != accountId {
            if !dcAccounts.select(id: accountId) {
                return false
            }
            guard let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return false }
            appDelegate.reloadDcContext()
        } else {
            // check if webxdc is already opened
            if let topViewController = navigationController.topViewController,
               let webxdcController = topViewController as? WebxdcViewController,
               webxdcController.messageId == messageId {
                // do nothing, the app shows the correct view
                return true
            }
            // fm: or it is a tab of the contact on top: it comes to the front there, the page as it was left.
            // A new screen for the contact would load the app again and lose the place in it.
            if tabsOnTop(chatId: chatId)?.showInTab(messageId: messageId) == true {
                return true
            }
        }

        let dcContext = dcAccounts.getSelected()
        let dcMsg = dcContext.getMessage(id: messageId)
        if dcMsg.isValid, dcMsg.type == DC_MSG_WEBXDC {
            showChat(chatId: chatId, msgId: messageId, openHighlightedMsg: true, animated: false, clearViewControllerStack: true)
            return true
        } else {
            return false
        }
    }

    private func handleOpenChatDeeplink(url: URL) -> Bool {
        guard let appDelegate = UIApplication.shared.delegate as? AppDelegate,
              let parameters = url.queryParameters,
              let accountId = parameters["accountId"].map(Int32.init)?.map(Int.init),
              let chatId = parameters["chatId"].map(Int32.init)?.map(Int.init) else {
            logger.error("Missing parameters in URL \(url)")
            return false
        }

        if dcAccounts.getSelected().id != accountId {
            if !dcAccounts.select(id: accountId) {
                return false
            }
            appDelegate.reloadDcContext()
        } else {
            // check if chat is already opened
            if bringChatToFront(chatId: chatId) {
                // the app shows the correct view; fm: its Chat tab is in front now
                return true
            }
        }

        let chat = dcAccounts.getSelected().getChat(chatId: chatId)
        if chat.isValid {
            showChat(chatId: chatId, animated: false, clearViewControllerStack: true)
        }
        return true
    }
    
    private func handleShareDeeplink(url: URL) -> Bool {
        guard let parameters = url.queryParameters,
              let data = parameters["data"]?.data(using: .utf8),
              let providers = try? JSONDecoder().decode([CodableNSItemProvider].self, from: data)
        else {
            logger.error("Missing data parameter or incorrect format in URL \(url)")
            return false
        }

        RelayHelper.shared.setShareItems(items: providers)

        // Switch account if needed
        if let appDelegate = UIApplication.shared.delegate as? AppDelegate,
           let accountId = parameters["accountId"].map(Int32.init)?.map(Int.init) {
            if dcAccounts.getSelected().id != accountId {
                if !dcAccounts.select(id: accountId) { return false }
                appDelegate.reloadDcContext()
            }
        }

        // Ask for sending messages
        if let chatId = parameters["chatId"].map(Int32.init)?.map(Int.init) {
            showChat(chatId: chatId)
        } else {
            navigationController.popToRootViewController(animated: false)
        }

        return true
    }

    func handleMailtoURL(_ url: URL, askToChat: Bool = true) {
        if RelayHelper.shared.parseMailtoUrl(url) {
            navigationController.popToRootViewController(animated: false)
            if let controller = navigationController.viewControllers.first as? ChatListViewController {
                controller.handleMailto(askToChat: askToChat)
            }
        } else {
            logger.warning("Could not parse mailto: URL")
        }
        RelayHelper.shared.finishRelaying()
    }

    func handleDeltaChatInvitation(url: URL, from viewController: UIViewController) {
        coordinate(qrCode: url.absoluteString, from: viewController)
    }

    func handleProxySelection(on viewController: UIViewController, dcContext: DcContext, proxyURL: String) {
        let host = dcContext.checkQR(qrCode: proxyURL).text1 ?? ""

        let selectAlert = UIAlertController(
            title: String.localized("proxy_use_proxy"),
            message: String.localized("proxy_use_proxy_confirm", host),
            preferredStyle: .alert
        )

        let cancelAction = UIAlertAction(title: String.localized("cancel"), style: .cancel)
        let selectAction = UIAlertAction(title: String.localized("proxy_use_proxy"), style: .default) { [weak self] _ in

            guard let self else { return }
            if dcContext.setConfigFromQR(qrCode: proxyURL) {
                dcAccounts.restartIO()
            }
        }

        selectAlert.addAction(cancelAction)
        selectAlert.addAction(selectAction)
        if proxyURL.starts(with: "http") {
            selectAlert.addAction(UIAlertAction(title: String.localized("open"), style: .default) { _ in
                if let url = URL(string: proxyURL) {
                    UIApplication.shared.open(url)
                }
            })
        }

        viewController.present(selectAlert, animated: true)
    }

    func handleQRCode(_ code: String) {
        if !dcAccounts.getSelected().isConfigured() {
            presentWelcomeController(accountCode: code)
        } else {
            coordinate(qrCode: code, from: navigationController)
        }
    }

    /// Works for both i.delta.chat and QR-codes
    func coordinate(qrCode code: String, from viewController: UIViewController) {
        let dcContext = dcAccounts.getSelected()
        let qrParsed: DcLot = dcContext.checkQR(qrCode: code)
        let state = Int32(qrParsed.state)
        switch state {
        case DC_QR_ASK_VERIFYCONTACT:
            let name = dcContext.getContact(id: qrParsed.id).displayName
            joinSecureJoin(
                alertMessage: .localizedStringWithFormat(.localized("ask_start_chat_with"), name),
                positiveButton: .localized("ok"),
                code: code,
                viewController: viewController,
                dcContext: dcContext
            )

        case DC_QR_ASK_VERIFYGROUP:
            let groupName = qrParsed.text1 ?? "ErrGroupName"
            joinSecureJoin(
                alertMessage: .localizedStringWithFormat(.localized("qrscan_ask_join_group"), groupName),
                positiveButton: .localized("join_group"),
                code: code,
                viewController: viewController,
                dcContext: dcContext
            )

        case DC_QR_ASK_VERIFYBROADCAST:
            let broadcastName = qrParsed.text1 ?? "ErrBroadcastName"
            joinSecureJoin(
                alertMessage: .localizedStringWithFormat(.localized("qrscan_ask_join_channel"), broadcastName),
                positiveButton: .localized("join_channel"),
                code: code,
                viewController: viewController,
                dcContext: dcContext
            )

        case DC_QR_ADDR, DC_QR_FPR_OK:
            let name = dcContext.getContact(id: qrParsed.id).displayName
            let msg = String.localizedStringWithFormat(String.localized(state==DC_QR_ADDR ? "ask_start_chat_with" : "qrshow_x_verified"), name)
            let alert = UIAlertController(title: msg, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.localized("cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: String.localized("start_chat"), style: .default, handler: { [weak self] _ in
                let chatId = dcContext.createChatByContactId(contactId: qrParsed.id)
                self?.showChat(chatId: chatId)
            }))
            viewController.present(alert, animated: true, completion: nil)

        case DC_QR_TEXT:
            let msg = String.localizedStringWithFormat(String.localized("qrscan_contains_text"), qrParsed.text1 ?? "")
            let alert = UIAlertController(title: msg, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.localized("cancel"), style: .cancel, handler: nil))
            alert.addAction(UIAlertAction(title: String.localized("global_menu_edit_copy_desktop"), style: .default, handler: { _ in
                UIPasteboard.general.string = qrParsed.text1
            }))
            viewController.present(alert, animated: true, completion: nil)

        case DC_QR_URL:
            let url = qrParsed.text1 ?? ""
            let msg = String.localizedStringWithFormat(String.localized("qrscan_contains_url"), url)
            let alert = UIAlertController(title: msg, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.localized("cancel"), style: .cancel, handler: nil))
            alert.addAction(UIAlertAction(title: String.localized("open"), style: .default, handler: { _ in
                if let url = URL(string: url) {
                    UIApplication.shared.open(url)
                }
            }))
            viewController.present(alert, animated: true, completion: nil)

        case DC_QR_ACCOUNT, DC_QR_LOGIN:
            let alert = UIAlertController(title: String.localized("confirm_add_transport"), message: qrParsed.text1, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.localized("cancel"), style: .cancel, handler: nil))
            alert.addAction(UIAlertAction(title: String.localized("ok"), style: .default, handler: { [weak self] _ in
                Utils.authenticateDeviceOwner(reason: String.localized("edit_transport")) { [weak self] in
                    guard let self = self else { return }
                    let settingsViewController = SettingsViewController(dcAccounts: dcAccounts)
                    let advancedViewController = AdvancedViewController(dcAccounts: dcAccounts)
                    let transportViewController = TransportListViewController(dcContext: dcContext, dcAccounts: dcAccounts, continueQrScan: code)
                    navigationController.setViewControllers([navigationController.viewControllers[0], settingsViewController, advancedViewController, transportViewController], animated: true)
                }
            }))
            viewController.present(alert, animated: true, completion: nil)

        case DC_QR_BACKUP2:
            // alert is shown in WelcomeViewController
            guard let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return }
            _ = dcAccounts.add()
            appDelegate.reloadDcContext(accountCode: code)

        case DC_QR_BACKUP_TOO_NEW:
            let alert = UIAlertController(title: String.localized("multidevice_receiver_needs_update"), message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.localized("ok"), style: .default, handler: nil))
            viewController.present(alert, animated: true)

        case DC_QR_WITHDRAW_VERIFYCONTACT:
            let alert = UIAlertController(title: String.localized("withdraw_verifycontact_explain"),
                                          message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.localized("cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: String.localized("withdraw_qr_code"), style: .destructive, handler: { _ in
                _ = dcContext.setConfigFromQR(qrCode: code)
            }))
            viewController.present(alert, animated: true)

        case DC_QR_REVIVE_VERIFYCONTACT, DC_QR_REVIVE_VERIFYGROUP, DC_QR_REVIVE_JOINBROADCAST:
            let alert = UIAlertController(title: String.localized("revive_verifycontact_explain"),
                                          message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.localized("cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: String.localized("revive_qr_code"), style: .default, handler: { _ in
                _ = dcContext.setConfigFromQR(qrCode: code)
            }))
            viewController.present(alert, animated: true)

        case DC_QR_WITHDRAW_VERIFYGROUP, DC_QR_WITHDRAW_JOINBROADCAST:
            guard let name = qrParsed.text1 else { return }
            let msg = String.localizedStringWithFormat(String.localized(state == DC_QR_WITHDRAW_JOINBROADCAST ? "withdraw_joinbroadcast_explain" : "withdraw_verifygroup_explain"), name)
            let alert = UIAlertController(title: msg, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.localized("cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: String.localized("withdraw_qr_code"), style: .destructive, handler: { _ in
                _ = dcContext.setConfigFromQR(qrCode: code)
            }))
            viewController.present(alert, animated: true)

        case DC_QR_PROXY:
            handleProxySelection(on: viewController, dcContext: dcContext, proxyURL: code)

        default:
            var msg = String.localizedStringWithFormat(String.localized("qrscan_contains_text"), code)
            if state == DC_QR_ERROR {
                if let errorMsg = qrParsed.text1 {
                    msg = errorMsg + "\n\n" + msg
                }
            }
            let alert = UIAlertController(title: msg, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.localized("cancel"), style: .cancel, handler: nil))
            alert.addAction(UIAlertAction(title: String.localized("global_menu_edit_copy_desktop"), style: .default, handler: { _ in
                UIPasteboard.general.string = msg
            }))
            viewController.present(alert, animated: true, completion: nil)
        }
    }

    private func joinSecureJoin(alertMessage: String, positiveButton: String, code: String, viewController: UIViewController, dcContext: DcContext) {
        let alert = UIAlertController(title: alertMessage,
                                      message: nil,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String.localized("cancel"), style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: positiveButton, style: .default, handler: { [weak self] _ in
            let chatId = dcContext.joinSecurejoin(qrCode: code)
            if chatId != 0 {
                self?.showChat(chatId: chatId)
            } else {
                viewController.logAndAlert(error: dcContext.lastErrorString)
            }
        }))
        viewController.present(alert, animated: true, completion: nil)
    }

    // MARK: - coordinator
    private func showChat(chatId: Int) {
        showChat(chatId: chatId, animated: false, clearViewControllerStack: true)
    }

    /// windows need to be created from their scene, otherwise eg. the system does not move bars above the keyboard
    func moveToWindow(_ window: UIWindow) {
        self.window.rootViewController = nil
        self.window = window
        initializeRootController()
    }

    func initializeRootController() {
        if dcAccounts.getSelected().isConfigured() {
            presentChatsController()
        } else {
            presentWelcomeController()
        }
    }

    func presentWelcomeController(accountCode: String? = nil) {

        let viewControllers: [UIViewController]

        if let accountCode {
            let qr = dcAccounts.getSelected().checkQR(qrCode: accountCode)
            if qr.state == DC_QR_BACKUP2 || qr.state == DC_QR_BACKUP_TOO_NEW {
                viewControllers = [WelcomeViewController(dcAccounts: dcAccounts, accountCode: accountCode)]
            } else {
                viewControllers = [
                    WelcomeViewController(dcAccounts: dcAccounts),
                    InstantOnboardingViewController(dcAccounts: dcAccounts, qrCodeData: accountCode)
                ]
            }
        } else {
            viewControllers = [WelcomeViewController(dcAccounts: dcAccounts)]
        }

        loginNavController.setViewControllers(viewControllers, animated: false)
        window.rootViewController = loginNavController
        window.makeKeyAndVisible()

        // the applicationIconBadgeNumber is remembered by the system even on reinstalls (just tested on ios 13.3.1),
        // to avoid appearing an old number of a previous installation, we reset the counter manually.
        // but even when this changes in ios, we need the reset as we allow account-deletion also in-app.
        NotificationManager.updateBadgeCounters(forceZero: true)
    }

    func presentChatsController() {
        window.rootViewController = navigationController
        window.makeKeyAndVisible()
    }

    func presentQrCodeController() {
        presentChatsController()
        let qr = QrViewController(dcContext: dcAccounts.getSelected())
        navigationController.present(UINavigationController(rootViewController: qr), animated: true)
    }

    func resetChatsController() {
        navigationController.setViewControllers([createChatListViewController()], animated: false)
        presentChatsController()
        NotificationManager.updateBadgeCounters()
    }
}

extension UIWindow {
    var appCoordinator: AppCoordinator? {
        // TODO: In the future we should get the scene delegate and get the app coordinator from there
        // Note that the following deprecation warning does not need to be fixed here
        (UIApplication.shared.delegate as? AppDelegate)?.appCoordinator
    }
}
