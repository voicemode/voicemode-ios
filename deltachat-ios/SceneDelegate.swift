import DcCore
import Intents
import UIKit

class SceneDelegate: UIResponder, UISceneDelegate, UNUserNotificationCenterDelegate {
    weak var appDelegate: AppDelegate?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        appDelegate = UIApplication.shared.delegate as? AppDelegate
        if let windowScene = scene as? UIWindowScene, let appDelegate = appDelegate {
            let window = UIWindow(windowScene: windowScene)
            window.backgroundColor = DcColors.defaultBackgroundColor
            window.tintColor = DcColors.primary // fm: Ink & Seal's gold tint
            UITableView.appearance().backgroundColor = DcColors.defaultBackgroundColor // fm: one ink; #000 is the call's
            appDelegate.window = window
            appDelegate.appCoordinator?.moveToWindow(window)
        }
        if let url = connectionOptions.urlContexts.first?.url {
            handle(url: url)
        }
        if let userActivity = launchActivity(in: connectionOptions.userActivities) {
            DispatchQueue.main.async { [weak self] in
                self?.scene(scene, continue: userActivity)
            }
        }
    }


    func sceneWillEnterForeground(_ scene: UIScene) {
        logger.info("➡️ sceneWillEnterForeground")
        UserDefaults.setMainIoRunning()
        DcAccounts.shared.startIo()

        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            if let reachability = appDelegate?.reachability {
                if reachability.connection != .unavailable {
                    DcAccounts.shared.maybeNetwork()
                }
            }

            AppDelegate.emitMsgsChangedIfShareExtensionWasUsed()
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        logger.info("➡️ sceneDidBecomeActive")
        StartCallIntentHandler.updateVocabularyOnce()
        OneButton.shared.claim("became active")
        UserDefaults.setMainIoRunning()
        NotificationManager.updateBadgeCounters()
        NotificationManager.removeBarePushes() // fm: the app tells its messages itself from here on
        if DcAccounts.shared.getSelected().isConfigured() {
            // This supports the case that app clips stay installed and
            // keep handling i.delta.chat links instead of the main app which
            // shouldn't happen but would be pretty bad so better safe than sorry
            appDelegate?.handleAppClipInviteLink()
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        logger.info("⬅️ sceneWillResignActive")
        appDelegate?.registerBackgroundTask()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        logger.info("⬅️ sceneDidEnterBackground")
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        if userActivity.activityType == NSUserActivityTypeBrowsingWeb,
           let incomingURL = userActivity.webpageURL {
            logger.info("➡️ continue NSUserActivityTypeBrowsingWeb")
            handle(url: incomingURL)
        } else if let request = callRequest(in: userActivity) {
            logger.info("➡️ continue call intent")
            placeCall(handleValue: request.handleValue, hasVideo: request.hasVideo)
        } else {
            logger.info("➡️ continue unhandled intent")
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        logger.info("➡️ open url contexts")
        guard let url = URLContexts.first?.url else { return }
        handle(url: url)
    }

    /// What launched the app, when that is an activity and not a url: a call-back from Recents,
    /// or a tap on an invite link. Nothing else tells us of it.
    func launchActivity(in activities: Set<NSUserActivity>) -> NSUserActivity? {
        activities.first { callRequest(in: $0) != nil || $0.activityType == NSUserActivityTypeBrowsingWeb }
    }

    /// The handle and kind of a call that Recents (or Siri) asks for.
    /// Recents may still send the deprecated INStartAudioCallIntent.
    private func callRequest(in userActivity: NSUserActivity) -> (handleValue: String?, hasVideo: Bool)? {
        switch userActivity.interaction?.intent {
        case let intent as INStartCallIntent:
            return (intent.contacts?.first?.personHandle?.value, intent.callCapability == .videoCall)
        case let intent as INStartAudioCallIntent:
            return (intent.contacts?.first?.personHandle?.value, false)
        default:
            return nil
        }
    }

    /// Places a call to the chat a CallHandle names, selecting its account
    /// first. Any other handle, such as a chat name from an older build, only
    /// opens the app, as before.
    private func placeCall(handleValue: String?, hasVideo: Bool) {
        // before any profile switch: switching resets the chat list under a live call
        guard !CallManager.shared.isCalling() else {
            logger.warning("☎️ call intent ignored: already calling")
            return
        }
        guard let handleValue, let target = CallHandle.decode(handleValue) else {
            logger.info("☎️ call intent without a call handle")
            return
        }
        let dcAccounts = DcAccounts.shared
        if dcAccounts.getSelected().id != target.accountId {
            guard dcAccounts.select(id: target.accountId) else {
                logger.warning("☎️ call intent for unknown account \(target.accountId)")
                return
            }
            appDelegate?.reloadDcContext()
        }
        let dcContext = dcAccounts.getSelected()
        let dcChat = dcContext.getChat(chatId: target.chatId)
        guard dcChat.isValid else {
            logger.warning("☎️ call intent for unknown chat \(target.chatId)")
            return
        }
        CallManager.shared.placeOutgoingCall(dcContext: dcContext, dcChat: dcChat, hasVideoInitially: hasVideo)
    }

    func handle(url: URL) {
        switch url.scheme?.lowercased() {
        case "dcaccount", "dclogin",
             "https" where url.isDeltaChatInvitation:
            appDelegate?.appCoordinator.handleQRCode(url.absoluteString)
        case "openpgp4fpr":
            // Hack to format url properly
            let urlString = url.absoluteString
                .replacingOccurrences(of: "openpgp4fpr", with: "OPENPGP4FPR", options: .literal, range: nil)
                .replacingOccurrences(of: "%23", with: "#", options: .literal, range: nil)
            appDelegate?.appCoordinator.handleQRCode(urlString)
        case "mailto":
            appDelegate?.appCoordinator.handleMailtoURL(url)
        case "dev.voicemode.app.deeplink":
            appDelegate?.appCoordinator.handleDeepLinkURL(url)
        default:
            break
        }
    }
}
