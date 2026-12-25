import AudioToolbox
import AVFoundation
import Reachability
import UIKit
import UserNotifications
import DcCore
import SDWebImageWebPCoder
import Intents
import SDWebImageSVGKitPlugin

let logger = getDcLogger()

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private let dcAccounts = DcAccounts.shared
    @available(*, deprecated, renamed: "view.window.appCoordinator", message: "Get the coordinator through the UIWindow instead so in the future we can transition to multi scene")
    var appCoordinator: AppCoordinator!
    var locationManager: LocationManager!
    var notificationManager: NotificationManager!
    var callManager: CallManager?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    var reachability: Reachability?
    var window: UIWindow?
    lazy var callWindow: CallWindow = CallWindow(windowScene: window?.windowScene ?? {
        fatalError("Missing window scene")
    }())
    var notifyToken: String?
    private var launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    private var appFullyInitialized = false

    // purpose of `bgIoTimestamp` is to block rapidly subsequent calls to remote- or local-wakeups:
    //
    // `bgIoTimestamp` is set to enter-background or last remote- or local-wakeup;
    // in the minute after these events, subsequent remote- or local-wakeups are skipped
    // in favor to the chance of being awakened when it makes more sense
    // and to avoid issues with calling concurrent series of startIo/maybeNetwork/stopIo.
    private var bgIoTimestamp: Double = 0.0

    /// fm: when we last told the extension that we fetch a push's message ourselves (`LastSeconds`).
    private var pushedAt: Date?
    /// fm: until then we take it that the extension is at work, though it does not say so yet. It asks whether
    /// we run for 2 seconds first, and iOS may wake us for a push before it has started the extension.
    private var extensionDue: Date?

    /// Other processes like the Notification Service Extension can post
    /// DarwinNotification.appRunningQuestion in which case we reply with .appRunningConfirmation
    @objc func appRunningQuestion(notification: DarwinNotification) {
        guard UserDefaults.mainIoRunning else {
            ringWhatTheExtensionKeeps()
            return
        }
        let remaining = UIApplication.shared.backgroundTimeRemaining
        guard LastSeconds.takesAPush(remaining: remaining, inACall: callManager?.isCalling() == true) else {
            // fm: too late for its message to come in here. The extension fetches it, once our network is down
            logger.info("⬅️ few background time, \(remaining), a push is left to the extension")
            dcAccounts.stopIo()
            UserDefaults.setMainIoRunning(false)
            ringWhatTheExtensionKeeps()
            return
        }
        pushedAt = Date()
        DarwinNotificationCenter.current.post(.appRunningConfirmation)
        // fm: a push came, and this app tells its message itself. The push goes into the notification centre
        // as the extension ends (see its `silentNotification`): it is taken out again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NotificationManager.removeBarePushes() }
    }

    /// fm: the extension saw a call end while our network was down (`CallHandOver.over`).
    @objc func callOver(notification: DarwinNotification) {
        guard let over = CallHandOver.lastOver() else { return }
        callManager?.over(msgId: over.msgId, accountId: over.accountId, accepted: over.accepted)
    }

    /// fm: the extension fetches a push's message in our place, and we are still awake, as in the half minute
    /// after the phone is locked. A call it can't hand to CallKit, we ring: the app may, the extension may not.
    private func ringWhatTheExtensionKeeps() {
        extensionDue = Date() + 3
        guard UIApplication.shared.applicationState == .background else { return }
        var awake: UIBackgroundTaskIdentifier = .invalid
        let done = {
            guard awake != .invalid else { return }
            UIApplication.shared.endBackgroundTask(awake)
            awake = .invalid
        }
        awake = UIApplication.shared.beginBackgroundTask(expirationHandler: done)
        lookForKeptCall(until: Date() + 20) { rings, _ in
            if rings { UserDefaults.pushToDebugArray("☎️AWAKE") }
            done()
        }
    }

    // MARK: - app main entry point

    // `didFinishLaunchingWithOptions` is the main entry point
    // that is called if the app is started for the first time
    // or after the app is killed.
    //
    // - `didFinishLaunchingWithOptions` is also called before event methods as `didReceiveRemoteNotification` are called -
    //   either _directly before_ (if the app was killed) or _long before_ (if the app was suspended).
    //
    // - in some cases `didFinishLaunchingWithOptions` is called _instead_ an event method and `launchOptions` tells the reason;
    //   the event method may or may not be called in this case, see #1542 for some deeper information.
    //
    // `didFinishLaunchingWithOptions` is _not_ called
    // when the app wakes up from "suspended" state
    // (app is in memory in the background but no code is executed, IO stopped)
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // explicitly ignore SIGPIPE to avoid crashes, see https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/NetworkingOverview/CommonPitfalls/CommonPitfalls.html
        // setupCrashReporting() may create an additional handler, but we do not want to rely on that
        signal(SIGPIPE, SIG_IGN)

        logger.info("➡️ didFinishLaunchingWithOptions")
        DarwinNotificationCenter.current.addObserver(self, selector: #selector(Self.appRunningQuestion), for: .appRunningQuestion)
        DarwinNotificationCenter.current.addObserver(self, selector: #selector(Self.callOver), for: .callOver)
        callManager = CallManager.shared
        UserDefaults.standard.populateDefaultEmojis()
        UserDefaults.setMainIoRunning()
        UNUserNotificationCenter.current().delegate = self

        SDImageCodersManager.shared.addCoder(SDImageWebPCoder.shared)
        SDImageCodersManager.shared.addCoder(SDImageSVGKCoder.shared)

        dcAccounts.openDatabase(writeable: true)
        migrateToDcAccounts()

        self.launchOptions = launchOptions
        continueDidFinishLaunchingWithOptions()
        return true
    }

    // finishes the app initialization which depends on the successful access to the keychain
    func continueDidFinishLaunchingWithOptions() {
        if let sharedUserDefaults = UserDefaults.shared, !sharedUserDefaults.bool(forKey: UserDefaults.hasSavedKeyToKeychain) {
            // we can assume a fresh install (UserDefaults are deleted on app removal)
            // -> reset the keychain (which survives removals of the app) in case the app was removed and reinstalled.
            if !KeychainManager.deleteDBSecrets() {
                logger.warning("Failed to delete DB secrets")
            }
        }

        do {
            self.reachability = try Reachability()
        } catch {
            // TODO: Handle
        }

        let accountIds = dcAccounts.getAll()
        for accountId in accountIds {
            let dcContext = dcAccounts.get(id: accountId)
            if !dcContext.isOpen() {
                do {
                    let secret = try KeychainManager.getAccountSecret(accountID: accountId)
                    if !dcContext.open(passphrase: secret) {
                        logger.error("Failed to open database for account \(accountId)")
                    }
                } catch KeychainError.accessError(let message, let status) {
                    logger.error("Keychain error. \(message). Error status: \(status)")
                    return
                } catch KeychainError.unhandledError(let message, let status) {
                    logger.error("Keychain error. \(message). Error status: \(status)")
                } catch {
                    logger.error("\(error)")
                }
            }

            // migration 2025-12-18: the option was removed, reverting to default
            dcContext.setConfigInt("webxdc_realtime_enabled", 1)
            // /migration 2025-12-18

            dcContext.refreshOurRelays() // fm
        }

        if dcAccounts.getAll().isEmpty, dcAccounts.add() == 0 {
           fatalError("Could not initialize a new account.")
        }

        if window == nil { // if the scene is already connected, its window is used
            window = UIWindow(frame: UIScreen.main.bounds)
        }
        guard let window = window else {
            fatalError("window was nil in app delegate")
        }
        window.backgroundColor = DcColors.defaultBackgroundColor
        installEventHandler()
        appCoordinator = AppCoordinator(window: window, dcAccounts: dcAccounts)
        locationManager = LocationManager(dcAccounts: dcAccounts)
        UIApplication.shared.setMinimumBackgroundFetchInterval(UIApplication.backgroundFetchIntervalMinimum)
        notificationManager = NotificationManager(dcAccounts: dcAccounts)
        setStockTranslations()
        dcAccounts.startIo()

        if let reachability {
            reachability.whenReachable = { reachability in
                // maybeNetwork() shall not be called in ui thread;
                // Reachability::reachabilityChanged uses DispatchQueue.main.async only
                logger.info("network: reachable \(reachability.connection.description)")
                DispatchQueue.global().async {
                    self.dcAccounts.maybeNetwork()
                    if self.notifyToken == nil && self.dcAccounts.getSelected().isConfigured() {
                        self.registerForNotifications()
                        self.prepopulateWidget()
                    }
                }
            }

            reachability.whenUnreachable = { _ in
                logger.info("network: not reachable")
                DispatchQueue.global().async {
                    self.dcAccounts.maybeNetworkLost()
                }
            }

            do {
                try reachability.startNotifier()
            } catch {
                logger.error("Unable to start notifier")
            }
        }

        if let notificationOption = launchOptions?[.remoteNotification] {
            logger.info("Notifications: remoteNotification: \(String(describing: notificationOption))")
            UserDefaults.pushToDebugArray("📡'")
            performFetch()
        }

        if dcAccounts.getSelected().isConfigured() {
            registerForNotifications()
            prepopulateWidget()
            handleAppClipInviteLink()
        }

        launchOptions = nil
        appFullyInitialized = true
    }

    /// Forward an invite link stored by DcAppClip before the app was installed to the QR handler.
    func handleAppClipInviteLink() {
        guard dcAccounts.getSelected().isConfigured() else { return }
        let inviteLinkKey = "appClipInviteLink"
        guard let inviteLink = UserDefaults.shared?.string(forKey: inviteLinkKey) else { return }
        UserDefaults.shared?.removeObject(forKey: inviteLinkKey)
        appCoordinator.handleQRCode(inviteLink)
    }

    // MARK: - app lifecycle

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        logger.info("➡️ applicationProtectedDataDidBecomeAvailable")
        if !appFullyInitialized {
            continueDidFinishLaunchingWithOptions()
        }
    }

    func applicationProtectedDataWillBecomeUnavailable(_ application: UIApplication) {
        logger.info("⬅️ applicationProtectedDataWillBecomeUnavailable")
    }

    static func emitMsgsChangedIfShareExtensionWasUsed() {
        if let userDefaults = UserDefaults.shared, userDefaults.bool(forKey: UserDefaults.hasExtensionAttemptedToSend) {
            userDefaults.removeObject(forKey: UserDefaults.hasExtensionAttemptedToSend)

            NotificationCenter.default.post(name: Event.messagesChanged, object: nil, userInfo: [
                "message_id": Int(0),
                "chat_id": Int(0),
            ])
        }
    }

    func applicationWillTerminate(_: UIApplication) {
        logger.info("⬅️ applicationWillTerminate")
        if callManager?.isCalling() == true {
            callManager?.endCallControllerAndHideUI()
            // We need to block here because otherwise the io will stop
            // before letting the other participant know the call ended.
            // Our implementation of the applicationWillTerminate method
            // has approximately five seconds to perform any tasks
            // and return according to the doc so this safely blocks termination.
            sleep(1)
        }
        uninstallEventHandler()
        dcAccounts.closeDatabase()
        if let reachability = reachability {
            reachability.stopNotifier()
        }
    }


    // MARK: - fade out app smoothly

    // let the app run in background for a little while
    // eg. to complete sending messages out and to react to responses.
    func registerBackgroundTask() {
        logger.info("⬅️ registering background task")
        bgIoTimestamp = Double(Date().timeIntervalSince1970)
        unregisterBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            // usually, the background thread is finished before in maybeStop()
            logger.info("⬅️ background expirationHandler called")
            self?.unregisterBackgroundTask()
        }
        maybeStop()
    }

    private func unregisterBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    private func maybeStop() {
        // fm: near the end each second counts
        let wait: TimeInterval = UIApplication.shared.backgroundTimeRemaining < LastSeconds.stop + 3 ? 1 : 3
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            let app = UIApplication.shared
            if app.applicationState != .background {
                logger.info("⬅️ no longer in background")
                self.unregisterBackgroundTask()
            } else if LastSeconds.mustStop(remaining: app.backgroundTimeRemaining, pushedAt: self.pushedAt, inACall: self.callManager?.isCalling() == true) {
                logger.info("⬅️ few background time, \(app.backgroundTimeRemaining), stopping")
                self.dcAccounts.stopIo()
                UserDefaults.setMainIoRunning(false)

                // to avoid 0xdead10cc exceptions, scheduled jobs need to be done before we get suspended;
                // we increase the probabilty that this happens by waiting a moment before calling unregisterBackgroundTask()
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    logger.info("⬅️ few background time, \(app.backgroundTimeRemaining), done")
                    self.unregisterBackgroundTask()
                }
            } else {
                logger.info("⬅️ remaining background time: \(app.backgroundTimeRemaining)")
                self.maybeStop()
            }
        }
    }


    // MARK: - background fetch and notifications

    // asks the user if they want to get notifications shown.
    // nb: the alert dialog could be avoided by using `.provisional`,
    // https://developer.apple.com/documentation/usernotifications/asking_permission_to_use_notifications
    func registerForNotifications() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            self.notifyToken = nil
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                DispatchQueue.main.async {
                    if !granted || error != nil {
                        logger.warning("Notifications: Permission not granted, \(error?.localizedDescription ?? "no error")")
                    } else {
                        logger.info("Notifications: Permission granted")
                        // register on apple's server for notifications: we get the needed token in `didRegisterForRemoteNotificationsWithDeviceToken`
                        // or an error in `didFailToRegisterForRemoteNotificationsWithError`
                        UIApplication.shared.registerForRemoteNotifications()
                    }
                    self.askForMicrophone()
                }
            }
        }
    }

    /// Asked once there is a profile that can be called: a call can be answered
    /// on the lock screen, where iOS can't ask and the caller would hear nothing.
    private func askForMicrophone() {
        guard UIApplication.shared.applicationState != .background else { return }
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            logger.info("Microphone: permission \(granted ? "granted" : "refused")")
        }
    }

    public func prepopulateWidget() {
        if #available(iOS 17.0, *) {
            UserDefaults.shared?.prepopulateWidget()
        }
    }

    // `didRegisterForRemoteNotificationsWithDeviceToken` is called by iOS
    // when the call to `UIApplication.shared.registerForRemoteNotifications` succeeded.
    //
    // we pass the received token to the app's notification server then.
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let tokenParts = deviceToken.map { data in String(format: "%02.2hhx", data) }
        // fm: a Release build signed for development (the dev link's) has a token for Apple's test server
        // too, and must say so: the notifier takes a bare token to the real server, which refuses it.
        #if DEBUG || FM_SANDBOX_PUSH
            let notifyToken = "sandbox:" + tokenParts.joined()
        #else
            let notifyToken = tokenParts.joined()
        #endif
        #if DEBUG // the logger has `debug` in a debug build alone
            logger.debug("Notifications: Token: \(notifyToken)")
        #endif
        logger.info("Notifications: Registered")
        self.notifyToken = notifyToken
        dcAccounts.setPushToken(token: notifyToken)
        if dcAccounts.isFreshlyAdded(id: dcAccounts.getSelected().id) {
            dcAccounts.maybeNetwork()
        }
    }

    // `didFailToRegisterForRemoteNotificationsWithError` is called by iOS
    // when the call to `UIApplication.shared.registerForRemoteNotifications` failed.
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        logger.error("Notifications: Failed to register: \(error)")
    }

    // `didReceiveRemoteNotification` is called by iOS when a remote notification is received.
    //
    // we need to ensure IO is running as the function may be called from suspended state
    // (with app in memory, but gracefully shut down before; sort of freezed).
    // if the function was not called from suspended state,
    // the call to startIo() did nothing, therefore, interrupt and force fetch.
    //
    // we have max. 30 seconds time for our job and to call the completion handler.
    // as the system tracks the elapsed time, power usage, and data costs, we return faster,
    // after 10 seconds, things should be done.
    // (see https://developer.apple.com/documentation/uikit/uiapplicationdelegate/1623013-application)
    // (at some point it would be nice if we get a clear signal from the core)
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        logger.info("➡️ Notifications: didReceiveRemoteNotification")
        UserDefaults.pushToDebugArray("📡")
        performFetch(extensionComes: CallHandOver.startsTheExtension(userInfo), completionHandler: completionHandler)
    }

    // `performFetchWithCompletionHandler` is called by iOS on local wakeup.
    //
    // this requires "UIBackgroundModes: fetch" to be set in Info.plist
    // ("App downloads content from the network" in Xcode)
    //
    // we have 30 seconds time for our job, things are quite similar as in `didReceiveRemoteNotification`
    func application(_ application: UIApplication, performFetchWithCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        logger.info("➡️ Notifications: performFetchWithCompletionHandler")
        UserDefaults.pushToDebugArray("🏠")
        performFetch(completionHandler: completionHandler)
    }

    /// `extensionComes`, fm: the push that woke us starts the extension as well. Then we fetch nothing: the two
    /// would fetch at once, and while we fetch we tell the extension of the next push that we run, though our
    /// one fetch may be past the place its message goes to.
    private func performFetch(extensionComes: Bool = false, completionHandler: ((UIBackgroundFetchResult) -> Void)? = nil) {
        // `didReceiveRemoteNotification` and`performFetchWithCompletionHandler` might be called if we're fetching instantly in foreground already
        if appIsInForeground() {
            logger.info("➡️ app already in foreground")
            UserDefaults.pushToDebugArray("ABORT1_APP_IN_FG")
            completionHandler?(.newData)
            return
        }

        // fm: a call that CallKit would not take from the extension is rung from here, before anything is fetched
        if extensionComes, !UserDefaults.mainIoRunning { extensionDue = Date() + 5 }
        lookForKeptCall(until: Date() + 20) { [weak self] rings, extensionFetched in
            if rings || extensionFetched || extensionComes {
                UserDefaults.pushToDebugArray(rings ? "☎️WOKEN" : extensionFetched ? "ABORT2_NSE_RUNNING" : "ABORT6_NSE_COMES")
                completionHandler?(.newData)
            } else {
                self?.fetchInBackground(completionHandler: completionHandler)
            }
        }
    }

    /// Asks again while the extension may still have the call (`CallHandOver.look`). Then: does the app ring one,
    /// and has the extension fetched meanwhile? iOS lets us run for 30 seconds, or until `completionHandler` is called.
    private func lookForKeptCall(until end: Date, extensionFetched: Bool = false, then: @escaping (_ rings: Bool, _ extensionFetched: Bool) -> Void) {
        let fetches = UserDefaults.nseFetching
        let due = extensionDue.map { $0 > Date() } ?? false
        switch CallHandOver.look(CallHandOver.kept, extensionRuns: fetches || due) {
        case .ring:
            dcAccounts.sendQueuedCallPayload()
            then(true, extensionFetched)
        case .wait where Date() < end:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.lookForKeptCall(until: end, extensionFetched: extensionFetched || fetches, then: then)
            }
        default:
            then(false, extensionFetched)
        }
    }

    private func fetchInBackground(completionHandler: ((UIBackgroundFetchResult) -> Void)?) {
        // abort if NSE is runnig; core cannot start I/O twice
        if UserDefaults.nseFetching {
            logger.info("➡️ NSE already running")
            UserDefaults.pushToDebugArray("ABORT2_NSE_RUNNING")
            completionHandler?(.newData)
            return
        }

        // from time to time, `didReceiveRemoteNotification` and `performFetchWithCompletionHandler`
        // are actually called at the same millisecond.
        //
        // therefore, if last fetch is less than a minute ago, we skip this call;
        // this also lets the completionHandler being called earlier so that we maybe get awakened when it makes more sense.
        //
        // nb: calling the completion handler with .noData results in less calls overall.
        // if at some point we do per-message-push-notifications, we need to tweak this gate.
        let nowTimestamp = Double(Date().timeIntervalSince1970)
        if nowTimestamp < bgIoTimestamp + 60 {
            logger.info("➡️ fetch was just executed, skipping")
            UserDefaults.pushToDebugArray("ABORT3_SKIP")
            completionHandler?(.newData)
            return
        }
        bgIoTimestamp = nowTimestamp

        // make sure to balance each call to `beginBackgroundTask` with `endBackgroundTask`
        var backgroundTask: UIBackgroundTaskIdentifier = .invalid
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            // usually, this handler is not used as we are taking care of timings below.
            logger.info("⬅️ finishing fetch by system urgency requests")
            UserDefaults.pushToDebugArray("ERR1_URGENCY")
            self?.dcAccounts.stopIo()
            UserDefaults.setMainIoRunning(false)
            completionHandler?(.newData)
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
            }
        }

        // move work to non-main thread to not block UI (otherwise, in case we get suspended, the app is blocked totally)
        // (we are using `qos: default` as `qos: .background` may be delayed by tens of minutes)
        DispatchQueue.global().async { [weak self] in
            guard let self else { completionHandler?(.failed); return }

            self.addDebugFetchTimestamp()
            self.dcAccounts.fetchSemaphore = DispatchSemaphore(value: 0)

            // backgroundFetch() pauses IO as needed
            UserDefaults.setMainIoRunning()

            if !self.dcAccounts.backgroundFetch(timeout: 20) {
                logger.error("backgroundFetch failed")
                UserDefaults.self.pushToDebugArray("ERR2_CORE")
            }

            // fm: on main, and not when a call came in with this fetch: it rings, and its network runs on
            // (startIoForACall, which may run before this or after)
            let fetchBegan = Date(timeIntervalSince1970: nowTimestamp)
            DispatchQueue.main.async {
                if !self.appIsInForeground(), (self.callManager?.ioStartedForACallAt ?? .distantPast) < fetchBegan {
                    UserDefaults.setMainIoRunning(false) // this also improves resilience: if we crashed before, NSE would never run otherwise
                }
            }

            // wait for DC_EVENT_ACCOUNTS_BACKGROUND_FETCH_DONE;
            // without IO being started, more events that could interfere with shutdown are not added
            _ = self.dcAccounts.fetchSemaphore?.wait(timeout: .now() + 20)
            self.dcAccounts.fetchSemaphore = nil

            let diff = Double(Date().timeIntervalSince1970) - nowTimestamp
            logger.info("⬅️ finishing fetch in \(diff) s")

            // to avoid 0xdead10cc exceptions, scheduled jobs need to be done before we get suspended;
            // we increase the probabilty that this happens by waiting a moment before calling completionHandler()
            usleep(1_000_000)
            logger.info("⬅️ fetch done")

            UserDefaults.pushToDebugArray(String(format: "OK3 %.3fs", diff))
            completionHandler?(.newData)
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
            }
        }
    }


    // MARK: - handle notification banners

    // This method will be called if an incoming message was received while the app was in foreground.
    // We don't show foreground notifications in the notification center because they don't get grouped properly
    func userNotificationCenter(_: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let content = notification.request.content
        // The foreground check is necessary as this function is called when in app switcher
        let inSight = appIsInForeground() && appCoordinator.isShowing(content.userInfo["message_id"] as? Int, chatId: content.userInfo["chat_id"] as? Int ?? -1,
                                                                      accountId: content.userInfo["account_id"] as? Int ?? -1)
        let options = NotificationManager.howToShow(content, inSight: inSight, underACall: !callWindow.isHidden)
        logger.info("Notifications: in front, \(options.contains(.banner) ? "a banner" : "silent")")
        completionHandler(options)
    }

    // this method will be called if the user tapped on a notification
    func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        let chatId = userInfo["chat_id"] as? Int
        let msgId = userInfo["message_id"] as? Int
        if let accountId = userInfo["account_id"] as? Int {
            let prevAccountId = dcAccounts.getSelected().id
            if accountId != prevAccountId {
                if !dcAccounts.select(id: accountId) {
                    completionHandler()
                    return
                }
                UserDefaults.standard.setValue(prevAccountId, forKey: Constants.Keys.lastSelectedAccountKey)
                reloadDcContext()
            }

            if userInfo["open_as_overview"] as? Bool ?? false {
                appCoordinator.navigationController.popToRootViewController(animated: false)
            } else if let chatId {
                appCoordinator.showMessage(msgId, chatId: chatId)
                if userInfo["answer_call"] == nil {
                    // fm: tapped over a call's screen: what was asked for is under it, and the call goes on.
                    // After showMessage: the chat that comes out from under it marks its messages read.
                    callWindow.hideCallUI()
                }
            }
            if userInfo["answer_call"] != nil, let msgId {
                CallManager.shared.answerFromNotice(msgId: msgId, accountId: accountId)
            }
        }

        completionHandler()
    }


    // MARK: - misc.

    func migrateToDcAccounts() {
        let dbHelper = DatabaseHelper()
        if let databaseLocation = dbHelper.unmanagedDatabaseLocation {
            if dcAccounts.migrate(dbLocation: databaseLocation) == 0 {
                 fatalError("Account could not be migrated")
                 // TODO: show error message in UI
            }
            INInteraction.deleteAll(completion: nil)
        }
    }

    /// - Parameters:
    ///   - accountCode: optional string representation of dcaccounts: url, used to setup a new account
    func reloadDcContext(accountCode: String? = nil) {
        setStockTranslations()
        locationManager.reloadDcContext()
        if dcAccounts.getSelected().isConfigured() {
            appCoordinator.resetChatsController()
        } else {
            appCoordinator.presentWelcomeController(accountCode: accountCode)
        }
    }

    private var shouldShutdownEventLoop = false
    private var eventHandlerActive = false
    private var eventShutdownSemaphore = DispatchSemaphore(value: 0)

    private func installEventHandler() {
        if eventHandlerActive {
            return
        }
        eventHandlerActive = true
        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            let eventHandler = DcEventHandler(dcAccounts: self.dcAccounts)
            let eventEmitter = self.dcAccounts.getEventEmitter()
            logger.info("➡️ event emitter started")
            while !shouldShutdownEventLoop {
                guard let event = eventEmitter.getNextEvent() else { break }
                eventHandler.handleEvent(event: event)
            }
            logger.info("⬅️ event emitter finished")
            eventShutdownSemaphore.signal()
            eventHandlerActive = false
        }
    }

    private func uninstallEventHandler() {
        shouldShutdownEventLoop = true
        dcAccounts.stopIo() // stopIo will generate atleast one event to the event handler can shut down
        UserDefaults.setMainIoRunning(false)
        eventShutdownSemaphore.wait()
        shouldShutdownEventLoop = false
    }

    // Values calculated for connectivity view
    private func addDebugFetchTimestamp() {
        let nowTimestamp = Double(Date().timeIntervalSince1970)
        let timestamps = UserDefaults.standard.array(forKey: Constants.Keys.notificationTimestamps)
        var slidingTimeframe: [Double]
        if timestamps != nil, let timestamps = timestamps as? [Double] {
            slidingTimeframe = timestamps.filter({ nowTimestamp < $0 + 60 * 60 * 24 })
        } else {
            slidingTimeframe = [Double]()
        }
        slidingTimeframe.append(nowTimestamp)
        UserDefaults.standard.set(slidingTimeframe, forKey: Constants.Keys.notificationTimestamps)
    }

    private func setStockTranslations() {
        let dcContext = dcAccounts.getSelected()
        dcContext.setStockTranslation(id: DC_STR_NOMESSAGES, localizationKey: "chat_no_messages")
        dcContext.setStockTranslation(id: DC_STR_SELF, localizationKey: "self")
        dcContext.setStockTranslation(id: DC_STR_DRAFT, localizationKey: "draft")
        dcContext.setStockTranslation(id: DC_STR_VOICEMESSAGE, localizationKey: "voice_message")
        dcContext.setStockTranslation(id: DC_STR_IMAGE, localizationKey: "image")
        dcContext.setStockTranslation(id: DC_STR_VIDEO, localizationKey: "video")
        dcContext.setStockTranslation(id: DC_STR_AUDIO, localizationKey: "audio")
        dcContext.setStockTranslation(id: DC_STR_FILE, localizationKey: "file")
        dcContext.setStockTranslation(id: DC_STR_GIF, localizationKey: "gif")
        dcContext.setStockTranslation(id: DC_STR_ARCHIVEDCHATS, localizationKey: "chat_archived_label")
        dcContext.setStockTranslation(id: DC_STR_LOCATION, localizationKey: "location")
        dcContext.setStockTranslation(id: DC_STR_STICKER, localizationKey: "sticker")
        dcContext.setStockTranslation(id: DC_STR_DEVICE_MESSAGES, localizationKey: "device_talk")
        dcContext.setStockTranslation(id: DC_STR_SAVED_MESSAGES, localizationKey: "saved_messages")
        dcContext.setStockTranslation(id: DC_STR_DEVICE_MESSAGES_HINT, localizationKey: "device_talk_explain")
        dcContext.setStockTranslation(id: DC_STR_WELCOME_MESSAGE, localizationKey: "device_talk_welcome_message2")
        dcContext.setStockTranslation(id: DC_STR_SUBJECT_FOR_NEW_CONTACT, localizationKey: "systemmsg_subject_for_new_contact")
        dcContext.setStockTranslation(id: DC_STR_FAILED_SENDING_TO, localizationKey: "systemmsg_failed_sending_to")
        dcContext.setStockTranslation(id: DC_STR_CONFIGURATION_FAILED, localizationKey: "configuration_failed_with_error")
        dcContext.setStockTranslation(id: DC_STR_BAD_TIME_MSG_BODY, localizationKey: "devicemsg_bad_time")
        dcContext.setStockTranslation(id: DC_STR_UPDATE_REMINDER_MSG_BODY, localizationKey: "devicemsg_update_reminder")
        dcContext.setStockTranslation(id: DC_STR_REPLY_NOUN, localizationKey: "reply_noun")
        dcContext.setStockTranslation(id: DC_STR_SELF_DELETED_MSG_BODY, localizationKey: "devicemsg_self_deleted")
        dcContext.setStockTranslation(id: DC_STR_FORWARDED, localizationKey: "forwarded")
        dcContext.setStockTranslation(id: DC_STR_INCOMING_MESSAGES, localizationKey: "incoming_messages")
        dcContext.setStockTranslation(id: DC_STR_OUTGOING_MESSAGES, localizationKey: "outgoing_messages")
        dcContext.setStockTranslation(id: DC_STR_CONNECTED, localizationKey: "connectivity_connected")
        dcContext.setStockTranslation(id: DC_STR_CONNTECTING, localizationKey: "connectivity_connecting")
        dcContext.setStockTranslation(id: DC_STR_UPDATING, localizationKey: "connectivity_updating")
        dcContext.setStockTranslation(id: DC_STR_SENDING, localizationKey: "sending")
        dcContext.setStockTranslation(id: DC_STR_LAST_MSG_SENT_SUCCESSFULLY, localizationKey: "last_msg_sent_successfully")
        dcContext.setStockTranslation(id: DC_STR_ERROR, localizationKey: "error_x")
        dcContext.setStockTranslation(id: DC_STR_MESSAGES, localizationKey: "messages")
        dcContext.setStockTranslation(id: DC_STR_PART_OF_TOTAL_USED, localizationKey: "part_of_total_used")
        dcContext.setStockTranslation(id: DC_STR_SECURE_JOIN_STARTED, localizationKey: "secure_join_started")
        dcContext.setStockTranslation(id: DC_STR_SECURE_JOIN_REPLIES, localizationKey: "secure_join_replies")
        dcContext.setStockTranslation(id: DC_STR_SETUP_CONTACT_QR_DESC, localizationKey: "qrshow_join_contact_hint")
        dcContext.setStockTranslation(id: DC_STR_SECURE_JOIN_GROUP_QR_DESC, localizationKey: "qrshow_join_group_hint")
        dcContext.setStockTranslation(id: DC_STR_NOT_CONNECTED, localizationKey: "connectivity_not_connected")
        dcContext.setStockTranslation(id: DC_STR_GROUP_NAME_CHANGED_BY_YOU, localizationKey: "group_name_changed_by_you")
        dcContext.setStockTranslation(id: DC_STR_GROUP_NAME_CHANGED_BY_OTHER, localizationKey: "group_name_changed_by_other")
        dcContext.setStockTranslation(id: DC_STR_GROUP_IMAGE_CHANGED_BY_YOU, localizationKey: "group_image_changed_by_you")
        dcContext.setStockTranslation(id: DC_STR_GROUP_IMAGE_CHANGED_BY_OTHER, localizationKey: "group_image_changed_by_other")
        dcContext.setStockTranslation(id: DC_STR_ADD_MEMBER_BY_YOU, localizationKey: "add_member_by_you")
        dcContext.setStockTranslation(id: DC_STR_ADD_MEMBER_BY_OTHER, localizationKey: "add_member_by_other")
        dcContext.setStockTranslation(id: DC_STR_REMOVE_MEMBER_BY_YOU, localizationKey: "remove_member_by_you")
        dcContext.setStockTranslation(id: DC_STR_REMOVE_MEMBER_BY_OTHER, localizationKey: "remove_member_by_other")
        dcContext.setStockTranslation(id: DC_STR_GROUP_LEFT_BY_YOU, localizationKey: "group_left_by_you")
        dcContext.setStockTranslation(id: DC_STR_GROUP_LEFT_BY_OTHER, localizationKey: "group_left_by_other")
        dcContext.setStockTranslation(id: DC_STR_GROUP_IMAGE_DELETED_BY_YOU, localizationKey: "group_image_deleted_by_you")
        dcContext.setStockTranslation(id: DC_STR_GROUP_IMAGE_DELETED_BY_OTHER, localizationKey: "group_image_deleted_by_other")
        dcContext.setStockTranslation(id: DC_STR_LOCATION_ENABLED_BY_YOU, localizationKey: "location_enabled_by_you")
        dcContext.setStockTranslation(id: DC_STR_LOCATION_ENABLED_BY_OTHER, localizationKey: "location_enabled_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_DISABLED_BY_YOU, localizationKey: "ephemeral_timer_disabled_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_DISABLED_BY_OTHER, localizationKey: "ephemeral_timer_disabled_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_SECONDS_BY_YOU, localizationKey: "ephemeral_timer_seconds_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_SECONDS_BY_OTHER, localizationKey: "ephemeral_timer_seconds_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_1_HOUR_BY_YOU, localizationKey: "ephemeral_timer_1_hour_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_1_HOUR_BY_OTHER, localizationKey: "ephemeral_timer_1_hour_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_1_DAY_BY_YOU, localizationKey: "ephemeral_timer_1_day_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_1_DAY_BY_OTHER, localizationKey: "ephemeral_timer_1_day_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_1_WEEK_BY_YOU, localizationKey: "ephemeral_timer_1_week_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_1_WEEK_BY_OTHER, localizationKey: "ephemeral_timer_1_week_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_MINUTES_BY_YOU, localizationKey: "ephemeral_timer_minutes_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_MINUTES_BY_OTHER, localizationKey: "ephemeral_timer_minutes_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_HOURS_BY_YOU, localizationKey: "ephemeral_timer_hours_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_HOURS_BY_OTHER, localizationKey: "ephemeral_timer_hours_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_DAYS_BY_YOU, localizationKey: "ephemeral_timer_days_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_DAYS_BY_OTHER, localizationKey: "ephemeral_timer_days_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_WEEKS_BY_YOU, localizationKey: "ephemeral_timer_weeks_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_WEEKS_BY_OTHER, localizationKey: "ephemeral_timer_weeks_by_other")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_1_YEAR_BY_YOU, localizationKey: "ephemeral_timer_1_year_by_you")
        dcContext.setStockTranslation(id: DC_STR_EPHEMERAL_TIMER_1_YEAR_BY_OTHER, localizationKey: "ephemeral_timer_1_year_by_other")
        dcContext.setStockTranslation(id: DC_STR_BACKUP_TRANSFER_QR, localizationKey: "multidevice_qr_subtitle")
        dcContext.setStockTranslation(id: DC_STR_BACKUP_TRANSFER_MSG_BODY, localizationKey: "multidevice_transfer_done_devicemsg")
        dcContext.setStockTranslation(id: DC_STR_CHAT_PROTECTION_ENABLED, localizationKey: "chat_protection_enabled_tap_to_learn_more")
        dcContext.setStockTranslation(id: DC_STR_NEW_GROUP_SEND_FIRST_MESSAGE, localizationKey: "chat_new_group_hint")
        dcContext.setStockTranslation(id: DC_STR_MESSAGE_ADD_MEMBER, localizationKey: "member_x_added")
        dcContext.setStockTranslation(id: DC_STR_INVALID_UNENCRYPTED_MAIL, localizationKey: "invalid_unencrypted_tap_to_learn_more")
        dcContext.setStockTranslation(id: DC_STR_YOU_REACTED, localizationKey: "reaction_by_you")
        dcContext.setStockTranslation(id: DC_STR_REACTED_BY, localizationKey: "reaction_by_other")
        dcContext.setStockTranslation(id: DC_STR_REMOVE_MEMBER, localizationKey: "member_x_removed")
        dcContext.setStockTranslation(id: DC_STR_REMOVE_YOU_BY, localizationKey: "remove_you_by_other")
        dcContext.setStockTranslation(id: DC_STR_ADD_YOU_BY, localizationKey: "add_you_by_other")
        dcContext.setStockTranslation(id: DC_STR_REMOVE_YOU, localizationKey: "member_you_removed")
        dcContext.setStockTranslation(id: DC_STR_ADD_YOU, localizationKey: "member_you_added")
        dcContext.setStockTranslation(id: DC_STR_SECUREJOIN_WAIT, localizationKey: "secure_join_wait")
        dcContext.setStockTranslation(id: DC_STR_DONATION_REQUEST, localizationKey: "donate_device_msg")
        // VoiceMode asks for no donation: a pay prompt outside Apple's payment system
        // risks App Review guideline 3.1. Push the core's next check past any date.
        dcContext.setConfig("donation_request_next_check", String(Int64.max))
        dcContext.setStockTranslation(id: DC_STR_DECLINED_CALL, localizationKey: "declined_call")
        dcContext.setStockTranslation(id: DC_STR_CANCELED_CALL, localizationKey: "canceled_call")
        dcContext.setStockTranslation(id: DC_STR_MISSED_CALL, localizationKey: "missed_call")
        dcContext.setStockTranslation(id: DC_STR_CHANNEL_LEFT_BY_YOU, localizationKey: "channel_left_by_you")
        dcContext.setStockTranslation(id: DC_STR_SECURE_JOIN_CHANNEL_QR_DESC, localizationKey: "qrshow_join_channel_hint")
        dcContext.setStockTranslation(id: DC_STR_MSG_YOU_JOINED_CHANNEL, localizationKey: "you_joined_the_channel")
        dcContext.setStockTranslation(id: DC_STR_SECURE_JOIN_CHANNEL_STARTED, localizationKey: "secure_join_channel_started")
        dcContext.setStockTranslation(id: DC_STR_CHANNEL_NAME_CHANGED, localizationKey: "channel_name_changed")
        dcContext.setStockTranslation(id: DC_STR_CHANNEL_IMAGE_CHANGED, localizationKey: "channel_image_changed")
        dcContext.setStockTranslation(id: DC_STR_STATS_MSG_BODY, localizationKey: "stats_msg_body")
        dcContext.setStockTranslation(id: DC_STR_PROXY_ENABLED, localizationKey: "proxy_enabled")
        dcContext.setStockTranslation(id: DC_STR_PROXY_ENABLED_DESCRIPTION, localizationKey: "proxy_enabled_hint")
        dcContext.setStockTranslation(id: DC_STR_CHAT_UNENCRYPTED_EXPLANATON, localizationKey: "chat_unencrypted_explanation")
        dcContext.setStockTranslation(id: DC_STR_OUTGOING_AUDIO_CALL, localizationKey: "audio_call")
        dcContext.setStockTranslation(id: DC_STR_OUTGOING_VIDEO_CALL, localizationKey: "video_call")
        dcContext.setStockTranslation(id: DC_STR_INCOMING_AUDIO_CALL, localizationKey: "audio_call")
        dcContext.setStockTranslation(id: DC_STR_INCOMING_VIDEO_CALL, localizationKey: "video_call")
        dcContext.setStockTranslation(id: DC_STR_GROUP_DESCRIPTION_CHANGED_BY_YOU, localizationKey: "chat_description_changed_by_you")
        dcContext.setStockTranslation(id: DC_STR_GROUP_DESCRIPTION_CHANGED_BY_OTHER, localizationKey: "chat_description_changed_by_other")
        dcContext.setStockTranslation(id: DC_STR_MESSAGE_PINNED_BY_YOU, localizationKey: "message_pinned_by_you")
        dcContext.setStockTranslation(id: DC_STR_MESSAGE_PINNED_BY_OTHER, localizationKey: "message_pinned_by_other")
        dcContext.setStockTranslation(id: DC_STR_MESSAGE_UNPINNED_BY_YOU, localizationKey: "message_unpinned_by_you")
        dcContext.setStockTranslation(id: DC_STR_MESSAGE_UNPINNED_BY_OTHER, localizationKey: "message_unpinned_by_other")
    }

    func appIsInForeground() -> Bool {
        window?.windowScene?.activationState == .foregroundActive
    }
}

// MARK: - Siri
extension AppDelegate {
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        return intent is INStartCallIntent ? StartCallIntentHandler() : nil
    }
}

/// fm: what the app does with a push in the last seconds iOS leaves it in the background. The extension asks
/// whether the app runs, and stands down when it says so: then the app must still have the time to fetch.
/// It has said so with 13 seconds left, closed its network 4 seconds later, and a call was never heard.
enum LastSeconds {
    /// A push's message has come in 5 to 6 seconds after it, over mobile data.
    static let fetch: TimeInterval = 10
    /// With this much left the app closes its network and lets itself be suspended.
    static let stop: TimeInterval = 10
    /// The same whatever goes on: closing takes 3 seconds, and iOS ends an app that has not closed.
    static let last: TimeInterval = 6

    static func takesAPush(remaining: TimeInterval, inACall: Bool) -> Bool {
        inACall || remaining >= fetch + last
    }

    static func mustStop(remaining: TimeInterval, pushedAt: Date?, inACall: Bool, now: Date = Date()) -> Bool {
        if remaining < last { return true }
        if remaining >= stop || inACall { return false }
        guard let pushedAt else { return true }
        return abs(now.timeIntervalSince(pushedAt)) >= fetch
    }
}
