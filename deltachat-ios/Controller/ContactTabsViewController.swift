import UIKit
import UIKit.UIGestureRecognizerSubclass
import DcCore
import SDWebImage

/// A contact's screen: one tab above, the row of tabs at the bottom.
///
/// It is pushed where the chat screen was. The chat is its child from the
/// start and stays alive in every tab: the header is the chat's own, a draft
/// is kept, and coming back to Chat finds it where it was left. The other tabs
/// are made when first opened, and kept as well.
///
/// In the Session tab the chat stays on the screen too, with nothing but its
/// message box, over the Session View: one box, in one place, never moved.
final class ContactTabsViewController: UIViewController {
    let chat: ChatViewController
    var chatId: Int { chat.chatId }
    private let dcContext: DcContext

    /// The tab in front.
    private(set) var current: ContactTab = .chat
    private var tabs: [ContactTab] = [.chat]
    private var made: [ContactTab: UIViewController] = [:]
    /// The tab to open on, asked for before the view was there.
    private var startOn: ContactTab?

    /// The chat's guide message as of the last look, and the look's memo: a
    /// look reads a file a candidate, and the row is worked out on every message.
    private var guideId: Int?
    private var guideMemo = GuideXdc.Memo()
    /// The chat's newest Session View as of the last look, with its own memo:
    /// a look reads each app message's name.
    private var sessionId: Int?
    private var sessionMemo = GuideXdc.Memo()
    /// What came to the tabs not in front.
    private var news = TabNews()

    /// For tests: a last word on the facts, which a test cannot make true
    /// otherwise (a contact's status comes only with a message from it).
    var adjustFacts: ((inout ContactTabs.Facts) -> Void)?

    private let row = ContactTabsRow()
    private let backdrop = UIImageView()
    private var rowBottom: NSLayoutConstraint?
    private var rowWide: [NSLayoutConstraint] = []
    private var rowNarrow: [NSLayoutConstraint] = []

    /// What became of the message sent from the Session tab: a small line over the box.
    private var sentLine = SentLine()
    private lazy var sentButton: UIButton = {
        var look = UIButton.Configuration.plain()
        look.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4)
        look.baseForegroundColor = ContactTabsRow.unlit
        look.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13))
            return outgoing
        }
        // "Not sent. It's in Chat" names the place, so a tap goes there.
        let button = UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in self?.select(.chat) })
        button.accessibilityIdentifier = "sent-line"
        button.isHidden = true
        return button
    }()
    /// What the core says of a sent message: whether it has left, and whether it failed. Tests set it.
    var wordOnSent: ((Int) -> (left: Bool, failed: Bool))?
    /// A touch on the Session View puts the keyboard away. The page scrolls in a part of its own, so
    /// its scroll view's own way of doing that never fires.
    private lazy var keysAway = TouchDownRecognizer(target: self, action: #selector(touchedPage))

    /// Keeps a tap that was meant for something else from ringing.
    private var soundwaveGuard = Soundwave.Guard()
    /// Where the call button is now.
    var soundwavePlace: Soundwave.Place { soundwaveGuard.place }
    /// A clock that only goes forward, in seconds; and what a ring does. Tests set both.
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var onRing: (() -> Void)?
    /// Whether a call is on. Tests set it.
    var onCall: () -> Bool = { CallManager.shared.isCalling() }
    private var keyboardUp = false
    /// How much of this screen the keyboard covers.
    private var keyboardOverlap: CGFloat = 0
    private var popGestureWasOn: Bool?
    private weak var popGestureOwner: UINavigationController?
    /// The type of the newest thing that came for the Artifacts tab, for the page its dot opens on.
    private var newestArtifact: Int32?

    init(dcContext: DcContext, chatId: Int, highlightedMsg: Int? = nil) {
        self.dcContext = dcContext
        chat = ChatViewController(dcContext: dcContext, chatId: chatId, highlightedMsg: highlightedMsg)
        super.init(nibName: nil, bundle: nil)
        made[.chat] = chat
    }

    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// The header is the chat's own in every tab: its title, its buttons, its
    /// search field and its select mode come along with nothing copied.
    override var navigationItem: UINavigationItem { chat.navigationItem }

    // MARK: - lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DcColors.chatBackgroundColor
        // The chat's own ground, behind every tab: a tab with no picture of
        // its own (Artifacts, the empty Guide page) then does not blink to
        // black on a change of tab.
        backdrop.contentMode = .scaleAspectFill
        backdrop.clipsToBounds = true
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)
        setBackdrop()

        addChild(chat)
        chat.view.frame = view.bounds
        chat.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(chat.view)
        chat.didMove(toParent: self)

        row.translatesAutoresizingMaskIntoConstraints = false
        row.onSelect = { [weak self] tab in self?.select(tab) }
        view.addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: rowBelow)
        rowBottom = bottom
        // The row is the same in every tab, so no tab ever moves under the thumb.
        rowWide = [row.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
                   row.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14)]
        rowNarrow = [row.centerXAnchor.constraint(equalTo: view.centerXAnchor), row.widthAnchor.constraint(equalToConstant: 210)]
        NSLayoutConstraint.activate([bottom, row.heightAnchor.constraint(equalToConstant: ContactTabsRow.height)])
        view.insertSubview(sentButton, belowSubview: row)
        reloadTabs()
        updateRow()
        if let startOn {
            self.startOn = nil
            select(startOn)
        }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(chatChanged(_:)), name: Event.messagesChanged, object: nil)
        center.addObserver(self, selector: #selector(messageCame(_:)), name: Event.incomingMessage, object: nil)
        center.addObserver(self, selector: #selector(messagesNoticed(_:)), name: Event.messagesNoticed, object: nil)
        center.addObserver(self, selector: #selector(appUpdated(_:)), name: Event.webxdcStatusUpdate, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(chatChanged(_:)), name: Event.chatModified, object: nil)
        center.addObserver(self, selector: #selector(contactsChanged(_:)), name: Event.contactsChanged, object: nil)
        center.addObserver(self, selector: #selector(messageStateChanged(_:)), name: Event.messageReadDeliveredFailedReaction, object: nil)
    }

    // Only what is there in the tab in front appears and disappears. In Session
    // that is the chat too: its box works only while it believes it is there
    // (told it went, the box lost the focus the app asks for, and brought the
    // keyboard up by itself: measured). What it
    // does for the person's eyes when it appears, the marks of seen and noticed, it does
    // only while Chat is the tab in front.
    override var shouldAutomaticallyForwardAppearanceMethods: Bool { false }

    /// The screens that are there in a tab: its own, and in Session the chat with its box.
    private func there(in tab: ContactTab) -> [UIViewController] {
        let own = made[tab].map { [$0] } ?? []
        return tab == .session ? own + [chat] : own
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        there(in: current).forEach { $0.beginAppearanceTransition(true, animated: animated) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        there(in: current).forEach { $0.endAppearanceTransition() }
        if #available(iOS 26.0, *) {
            // iOS 26's swipe Back from the middle of the screen is off for the
            // whole contact, as it was for the chat alone: Artifacts and the
            // guide are swiped sideways, and Back from them is the list.
            // The swipe from the edge and the back button still go Back.
            popGestureOwner = navigationController
            if popGestureWasOn == nil {
                // Keep the first answer: a swipe Back started and let go
                // brings a second "appeared" with no "disappeared" between.
                popGestureWasOn = navigationController?.interactiveContentPopGestureRecognizer?.isEnabled
            }
            navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = false
        }
        sayHello()
    }

    /// The card, when it is due. A call hides it and does not use it up: it
    /// comes with the next agent opened.
    private func sayHello() {
        let said = UserDefaults.standard.bool(forKey: HelloTabs.saidKey)
        guard HelloTabs.isDue(said: said, tabs: tabs, onCall: onCall(), covered: presentedViewController != nil) else { return }
        UserDefaults.standard.set(true, forKey: HelloTabs.saidKey)
        present(HelloTabsViewController(), animated: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        there(in: current).forEach { $0.beginAppearanceTransition(false, animated: animated) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        there(in: current).forEach { $0.endAppearanceTransition() }
        if #available(iOS 26.0, *), let wasOn = popGestureWasOn {
            popGestureOwner?.interactiveContentPopGestureRecognizer?.isEnabled = wasOn
            popGestureWasOn = nil
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        rowBottom?.constant = rowBelow
        updateRow()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeTabs(rowHidden: rowHidden)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            setBackdrop()
        }
    }

    /// The picture chosen for the chats, or the one the app carries. Loaded
    /// the chat's way, so the two share one decoded picture.
    private func setBackdrop() {
        let carried = { [weak self] in
            guard let self else { return }
            backdrop.image = UIImage(named: traitCollection.userInterfaceStyle == .light ? "background_light" : "background_dark")
        }
        guard let name = UserDefaults.standard.string(forKey: Constants.Keys.backgroundImageName) else { return carried() }
        backdrop.sd_setImage(with: Utils.getBackgroundImageURL(name: name), placeholderImage: nil, options: [.retryFailed]) { _, error, _, _ in
            if error != nil {
                DispatchQueue.main.async { carried() }
            }
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil {
            // Back to the list. The chat saves its draft when it leaves its
            // parent, and inside the tabs it never does: tell it.
            chat.saveDraft()
        }
    }

    // MARK: - tabs

    /// Brings `tab` to the front. Nothing happens for a tab this contact has not got.
    /// Opening a tab sends nothing into the chat.
    func select(_ tab: ContactTab) {
        guard isViewLoaded else {
            startOn = tab
            return
        }
        guard tab != current, tabs.contains(tab), let to = controller(for: tab), made[current] != nil else { return }
        if tab != .chat {
            chat.view.endEditing(true)
        }
        if tab == .session {
            chat.leaveBars() // search and select end: the box found there is the plain one
        }
        if tab == .artifacts, row.dots.contains(.artifacts), let newestArtifact {
            // a dot brought the person: the page that holds the newest thing that lit it, not the one left
            (to as? AllMediaViewController)?.show(pageOf: newestArtifact)
        }
        let before = there(in: current)
        let after = tab == .session ? [to, chat] : [to]
        let leaving = before.filter { old in !after.contains { $0 === old } }
        let coming = after.filter { new in !before.contains { $0 === new } }
        attach(to)
        let onScreen = view.window != nil
        if onScreen {
            leaving.forEach { $0.beginAppearanceTransition(false, animated: false) }
            coming.forEach { $0.beginAppearanceTransition(true, animated: false) }
        }
        let was = current
        current = tab
        news.opened(tab)
        // The messages are never in sight on the way: they go before the chat's view comes for
        // its box, and come back only in Chat itself, or once that view has gone.
        if tab == .session {
            chat.onlyBox = true
        }
        after.forEach { $0.view.isHidden = false }
        leaving.forEach { $0.view.isHidden = true }
        if tab != .session {
            chat.onlyBox = false
        }
        if onScreen {
            leaving.forEach { $0.endAppearanceTransition() }
            coming.forEach { $0.endAppearanceTransition() }
        }
        if was == .session {
            sentLine.gone()
            drawSentLine()
            if tab == .chat {
                chat.cameToFront() // it never went away, so no "appeared" comes
            }
        }
        row.show(tabs, current: current)
        showDots()
        setGround()
        updateRow()
    }

    /// A web app's page has a ground of its own to its edges: while one is in
    /// front, the ground behind the header and the row is that same colour, so
    /// no edge shows between them. The guide's is black; the Session View's is
    /// the sheet's ink. Every other tab stands on the chat's own picture.
    /// The ink is a constant, never the page's colour of the moment: the Session
    /// View has a light look too (#fbfaf8), and the header's words are white.
    private func setGround() {
        let onPage = made[current].map(endsAtRow) ?? false
        backdrop.isHidden = onPage
        view.backgroundColor = !onPage ? DcColors.chatBackgroundColor : current == .session ? ContactTabsRow.ink : .black
    }

    /// Shows an app message that lives in one of the tabs there, and says
    /// whether it did. The chat asks before it pushes an app's screen: a
    /// second screen for the guide's message would, on closing, leave the
    /// realtime channel that the tab's copy listens on.
    @discardableResult
    func showInTab(messageId: Int, href: String? = nil) -> Bool {
        if !isViewLoaded {
            tabs = tabsNow()
        }
        guard let tab = home(of: messageId), tabs.contains(tab) else { return false }
        if let href, let web = controller(for: tab) as? WebxdcViewController {
            web.open(href: href)
        }
        select(tab)
        return true
    }

    /// The tab an app message lives in, when it lives in one: the chat's guide, and its newest Session View.
    private func home(of messageId: Int) -> ContactTab? {
        if messageId == guideId { return .guide }
        if messageId == sessionId { return .session }
        return nil
    }

    /// Whether the row has this tab now.
    func shows(_ tab: ContactTab) -> Bool { tabs.contains(tab) }

    /// Works the row out again from what the chat is now.
    func reloadTabs() {
        tabs = tabsNow()
        row.show(tabs, current: current)
        showDots()
        layRow()
        if !isTheChats(.guide, guideId) {
            remake(.guide)
        }
        if !isTheChats(.session, sessionId) {
            remake(.session)
        }
    }

    /// The row's width: three tabs or more fill the screen's width, two stand in its middle.
    private func layRow() {
        NSLayoutConstraint.deactivate(rowWide + rowNarrow)
        NSLayoutConstraint.activate(tabs.count > 2 ? rowWide : rowNarrow)
    }

    // MARK: - the soundwave

    /// Works out where the one call button is now and tells its guard, which
    /// starts a dead second at every new place. The message box draws what the
    /// guard knows.
    func updateSoundwave() {
        guard isViewLoaded else { return }
        let place = Soundwave.place(callable: chat.callable, tab: current, boxShown: !chat.hidesTabsRow,
                                    draftCanSend: chat.draft.canSend(), editingMessage: chat.draft.sendEditRequestForMsg != nil)
        soundwaveGuard.show(place, at: clock())
        let inBox = place != .none
        if chat.draft.soundwave != inBox {
            chat.draft.soundwave = inBox
        }
    }

    /// A tap on the soundwave in the message box: a call by voice, unless the
    /// button came under the thumb, or the person sent or rang, within the last second.
    func soundwaveTapped() {
        updateSoundwave()
        guard soundwaveGuard.rings(at: clock()) else { return }
        soundwaveGuard.rang(at: clock())
        if let onRing {
            onRing()
        } else {
            chat.ringByVoice()
        }
    }

    /// Whether a tap on the microphone opens the recorder: not in the second after a send,
    /// for it comes back where Send was, under a double tap's second tap.
    var microphoneListens: Bool { soundwaveGuard.records(at: clock()) }

    /// The chat sent a message; `messageId` is the core's, 0 when not known. From the Session tab
    /// the words show only when the agent takes them up, so a line over the box says what became of them.
    func sent(messageId: Int) {
        soundwaveGuard.sent(at: clock())
        guard current == .session, messageId > 0 else { return }
        sentLine.sent(messageId, at: clock())
        hearSent(messageId) // it may have left already
    }

    // MARK: - the line over the box

    @objc private func messageStateChanged(_ notification: Notification) {
        guard let id = notification.userInfo?["message_id"] as? Int else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, id == sentLine.messageId else { return }
            hearSent(id)
        }
    }

    private func hearSent(_ id: Int) {
        let word = wordOnSent?(id) ?? {
            let state = dcContext.getMessage(id: id).state
            return (state == DC_STATE_OUT_DELIVERED || state == DC_STATE_OUT_MDN_RCVD, state == DC_STATE_OUT_FAILED)
        }()
        let was = sentLine.shows
        sentLine.heard(id, left: word.left, failed: word.failed, at: clock())
        drawSentLine()
        if sentLine.shows == .sent, was != .sent {
            DispatchQueue.main.asyncAfter(deadline: .now() + SentLine.stays + 0.05) { [weak self] in self?.sentLineTick() }
        }
    }

    /// Time went by: "Sent to ..." goes after three seconds.
    func sentLineTick() {
        sentLine.tick(at: clock())
        drawSentLine()
    }

    private func drawSentLine() {
        let words = current == .session ? sentLine.words(name: dcContext.getChat(chatId: chatId).name) : nil
        // A failure is easy to miss in the grey of the other two, and it can be tapped.
        let failed = sentLine.shows == .failed
        sentButton.configuration?.title = failed ? words.map { $0 + " \u{203A}" } : words
        sentButton.configuration?.baseForegroundColor = failed ? UIColor(hexString: "E6EDF3") : ContactTabsRow.unlit
        sentButton.accessibilityLabel = words
        sentButton.isUserInteractionEnabled = failed
        if sentButton.isHidden != (words == nil) {
            sentButton.isHidden = words == nil
        }
        placeTabs(rowHidden: rowHidden)
    }

    /// The chat's message box moved: a second line, a picture, a reply, the keyboard.
    /// Only the Session View's place follows it, never the chat's, so it cannot go round.
    func boxMoved() {
        guard isViewLoaded, made[.session] != nil else { return }
        placeTabs(rowHidden: rowHidden)
    }

    @objc private func touchedPage() {
        if keyboardUp {
            chat.view.endEditing(true)
        }
    }

    /// Whether this chat's messages are before the person's eyes: Chat in front, or Session with a Session
    /// View on it, which shows the agent's words as they come. A banner for them then would come
    /// down over the very thing that shows them. Not the page that says there is no session yet.
    var showsItsMessages: Bool {
        current == .chat || (current == .session && made[.session] is WebxdcViewController)
    }

    /// Whether this message is before the person's eyes. The Session View shows the agent's words, but not a request
    /// for approval, and the agent stands still until the answer: over Session a request comes with its
    /// banner and its sound, one that was changed on its way or can't be read too. Any other file waits
    /// under the gold dot.
    func shows(messageId: Int?) -> Bool {
        guard showsItsMessages else { return false }
        guard current == .session, let messageId else { return true }
        return AtomCard(message: dcContext.getMessage(id: messageId)) == nil
    }

    private func tabsNow() -> [ContactTab] {
        ContactTabs.tabs(facts(), keeping: current)
    }

    private func controller(for tab: ContactTab) -> UIViewController? {
        if let controller = made[tab] { return controller }
        let controller: UIViewController
        switch tab {
        case .chat:
            controller = chat
        case .guide:
            if let guideId {
                let web = WebxdcViewController(dcContext: dcContext, messageId: guideId)
                web.liveInATab()
                controller = web
            } else {
                // Looking at the tab sends nothing: the guide goes into the chat when asked for.
                controller = GuideStartViewController(start: { [weak self] in self?.startGuide() })
            }
        case .artifacts:
            controller = AllMediaViewController(dcContext: dcContext, chatId: chatId, embedded: true)
        case .session:
            if let sessionId {
                let web = WebxdcViewController(dcContext: dcContext, messageId: sessionId)
                web.liveInATab()
                web.keepsClearOfKeyboard = false // it ends over the box, which rides on the keyboard
                controller = web
            } else {
                // The agent sends its Session View; until one is in the chat there is nothing to open.
                controller = NoSessionViewController()
            }
        }
        made[tab] = controller
        return controller
    }

    private func attach(_ controller: UIViewController) {
        guard controller.parent == nil else { return }
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.isHidden = true
        view.insertSubview(controller.view, belowSubview: chat.view) // the chat's box stands over the Session View
        if controller === made[.session] {
            controller.view.addGestureRecognizer(keysAway)
        }
        controller.didMove(toParent: self)
    }

    /// Whether a web tab's screen, if one is made, shows the app message the chat holds for it now.
    private func isTheChats(_ tab: ContactTab, _ id: Int?) -> Bool {
        switch made[tab] {
        case nil: return true
        case let web as WebxdcViewController: return web.messageId == id
        default: return id == nil // the page that stands there while the chat holds none
        }
    }

    /// Throws a tab's screen away, and makes it again if it is the one in front.
    private func remake(_ tab: ContactTab) {
        guard tab != .chat, let old = made[tab] else { return }
        made[tab] = nil
        let inFront = current == tab
        let onScreen = inFront && view.window != nil
        if old.parent === self {
            if onScreen { old.beginAppearanceTransition(false, animated: false) }
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
            if onScreen { old.endAppearanceTransition() }
        }
        guard inFront, let new = controller(for: tab) else { return }
        attach(new)
        if onScreen { new.beginAppearanceTransition(true, animated: false) }
        new.view.isHidden = false
        if onScreen { new.endAppearanceTransition() }
        setGround()
        updateRow()
    }

    /// "Start the guide": the one place a tab sends a message, and only on a tap.
    private func startGuide() {
        guard GuideXdc.findOrSend(in: dcContext, chatId: chatId) != nil else { return }
        reloadTabs()
    }

    private func facts() -> ContactTabs.Facts {
        let dcChat = dcContext.getChat(chatId: chatId)
        var facts = ContactTabs.Facts()
        facts.isMultiUser = dcChat.isMultiUser
        facts.isSelfTalk = dcChat.isSelfTalk
        facts.isDeviceTalk = dcChat.isDeviceTalk
        facts.isMailinglist = dcChat.isMailinglist
        facts.isChannel = dcChat.isInBroadcast || dcChat.isOutBroadcast
        facts.isContactRequest = dcChat.isContactRequest
        facts.agent = dcChat.getContactIds(dcContext).contains { id in
            let contact = dcContext.getContact(id: id)
            return AgentMark.isAgent(isBot: contact.isBot, status: contact.status)
        }
        facts.guideBundled = GuideXdc.bundled != nil
        facts.canSend = dcChat.canSend
        let appIds = GuideXdc.appIds(in: dcContext, chatId: chatId)
        guideId = guideMemo.answer(for: appIds, look: { GuideXdc.find(in: dcContext, ids: $0) })
        facts.hasGuide = guideId != nil
        sessionId = sessionMemo.answer(for: appIds, look: { SessionViewXdc.find(in: dcContext, ids: $0) })
        facts.hasSessionView = sessionId != nil
        adjustFacts?(&facts)
        return facts
    }

    @objc private func chatChanged(_ notification: Notification) {
        let changed = notification.userInfo?["chat_id"] as? Int ?? 0
        guard changed == chatId || changed == 0 else { return }
        DispatchQueue.main.async { [weak self] in self?.reloadTabs() }
    }

    /// Another's message came. The row is worked out first: the message may be
    /// the guide or the Session View that a tab now shows.
    @objc private func messageCame(_ notification: Notification) {
        guard let id = notification.userInfo?["message_id"] as? Int, notification.userInfo?["chat_id"] as? Int == chatId else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            reloadTabs()
            let type = dcContext.getMessage(id: id).type
            news.came(home: home(of: id), isArtifact: Self.isArtifact(type), on: current)
            if home(of: id) == nil, Self.isArtifact(type), current != .chat { // in front of Chat it lights nothing
                newestArtifact = type
            }
            showDots()
        }
    }

    @objc private func appUpdated(_ notification: Notification) {
        guard let id = notification.userInfo?["message_id"] as? Int else { return }
        DispatchQueue.main.async { [weak self] in
            // Every chat's apps are heard here, several agents' at a time: only this chat's guide can light a dot.
            guard let self, id == guideId else { return }
            news.updated(home: .guide, on: current)
            showDots()
        }
    }

    @objc private func messagesNoticed(_ notification: Notification) {
        guard notification.userInfo?["chat_id"] as? Int == chatId else { return }
        DispatchQueue.main.async { [weak self] in self?.showDots() }
    }

    /// What the Artifacts tab holds and a talk is not made of: a voice message is talk.
    private static func isArtifact(_ type: Int32) -> Bool {
        [DC_MSG_IMAGE, DC_MSG_GIF, DC_MSG_VIDEO, DC_MSG_FILE, DC_MSG_AUDIO, DC_MSG_WEBXDC].contains(type)
    }

    private func showDots() {
        row.dots = news.dots(on: current, unread: dcContext.getUnreadMessages(chatId: chatId))
    }

    @objc private func contactsChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.reloadTabs() }
    }

    // MARK: - the row and the keyboard

    /// How far the row's bottom sits under the safe area's: on a phone with a
    /// home bar it reaches 6 pt into the bar's strip, as drawn; on one
    /// without, it keeps 8 pt off the screen's edge.
    private var rowBelow: CGFloat { view.safeAreaInsets.bottom > 0 ? 6 : -8 }

    /// What the row adds to a tab's bottom safe area. Under a bar of the
    /// chat's: up to 1 pt under the row's top, since the message box keeps
    /// 10 pt of its own and so rests 9 above the row, as drawn. Under plain
    /// content (a chat that can't be written to, a list of files): 10 pt clear of the row.
    private func rowLift(for controller: UIViewController) -> CGFloat {
        let toRowTop = ContactTabsRow.height - rowBelow
        return controller === chat && chat.hasBottomBar ? toRowTop - 1 : toRowTop + 10
    }

    /// A web app is the one kind of tab that ends where the row begins: its
    /// page lays itself out to the edge of its view, and would put its own
    /// buttons under the row.
    private func endsAtRow(_ controller: UIViewController) -> Bool { controller is WebViewViewController }

    /// Gives each tab its place for the row as it is now: a web app's view
    /// ends 8 pt above the row; every other tab keeps the whole screen and
    /// gets the row as bottom safe area. The Session tab's screen ends 8 pt
    /// above the chat's message box instead, also while the box rides on the
    /// keyboard, and above the line that says what became of the sent message.
    private func placeTabs(rowHidden hidden: Bool) {
        let rowTop = view.bounds.maxY - view.safeAreaInsets.bottom - (ContactTabsRow.height - rowBelow)
        // In every tab, not in Session alone: a page that got its height only on the way in would lay
        // itself out again before the person's eyes, and its words hop.
        // nil for a chat with no box, and before the chat has laid itself out.
        var pageEnd = chat.boxTop.flatMap { $0 > 0 ? $0 - 8 : nil }
        if let boxEnd = pageEnd, !sentButton.isHidden {
            let size = sentButton.sizeThatFits(CGSize(width: view.bounds.width - 28, height: 40))
            sentButton.frame = CGRect(x: view.bounds.maxX - view.safeAreaInsets.right - 14 - size.width, y: boxEnd - size.height,
                                      width: size.width, height: size.height)
            pageEnd = sentButton.frame.minY - 6
        }
        for controller in made.values where controller.parent === self {
            var frame = view.bounds
            var inset: CGFloat = 0
            if let pageEnd, controller === made[.session] {
                if endsAtRow(controller) {
                    frame.size.height = pageEnd
                } else {
                    inset = max(0, view.bounds.maxY - view.safeAreaInsets.bottom - pageEnd + 2)
                }
            } else if !hidden {
                if endsAtRow(controller) {
                    frame.size.height = rowTop - 8
                } else {
                    inset = rowLift(for: controller)
                }
            }
            if controller.additionalSafeAreaInsets.bottom != inset {
                controller.additionalSafeAreaInsets.bottom = inset
            }
            if controller.view.frame != frame {
                controller.view.frame = frame
            }
        }
    }

    /// The row gives way to the keyboard, and to the chat's own bottom bars
    /// in search and select.
    private var rowHidden: Bool { keyboardUp || (current == .chat && chat.hidesTabsRow) }

    /// Shows or hides the row, and moves each tab's bottom edge with it. The
    /// tabs keep their full height: only their safe area changes, so the
    /// chat's own keyboard arithmetic sees the frame it always saw.
    func updateRow(animated: Bool = false, duration: TimeInterval = 0.25, options: UIView.AnimationOptions = [.curveEaseInOut]) {
        guard isViewLoaded else { return }
        updateSoundwave()
        let hidden = rowHidden
        row.isUserInteractionEnabled = !hidden
        row.accessibilityElementsHidden = hidden
        let change = { [self] in
            row.alpha = hidden ? 0 : 1
            placeTabs(rowHidden: hidden)
            view.layoutIfNeeded()
        }
        if animated, view.window != nil {
            UIView.animate(withDuration: duration, delay: 0, options: options.union(.beginFromCurrentState), animations: change)
        } else {
            change()
        }
        if !keyboardUp {
            // The chat sets its list's bottom inset from its message box, which
            // moves a moment after the safe area does.
            chat.setTableViewContentInset()
            DispatchQueue.main.async { [weak self] in
                guard let self, !keyboardUp else { return }
                chat.setTableViewContentInset()
            }
        }
    }

    @objc private func keyboardWillChange(_ notification: Notification) {
        guard isViewLoaded, let info = notification.userInfo,
              let end = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let hiding = notification.name == UIResponder.keyboardWillHideNotification
        let overlap = hiding ? 0 : view.bounds.intersection(view.convert(end, from: nil)).height
        if overlap != keyboardOverlap {
            keyboardOverlap = overlap
            soundwaveGuard.moved(at: clock()) // the box rides on the keyboard, and the soundwave in it
        }
        let isUp = overlap > view.safeAreaInsets.bottom + 20
        guard isUp != keyboardUp else { return }
        keyboardUp = isUp
        let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval ?? 0.25
        let curve = info[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 7
        updateRow(animated: true, duration: duration, options: UIView.AnimationOptions(rawValue: curve << 16))
    }
}

/// The row of tabs at the bottom of a contact: one button a tab, its word under its sign.
final class ContactTabsRow: UIView {
    static let height: CGFloat = 58
    /// Words or a sign on the gold: the sheet's ink, about 10 to 1. White on gold is 1.8.
    static let ink = UIColor(hexString: "0D1117")

    var onSelect: ((ContactTab) -> Void)?

    private let stack = UIStackView()
    private var shown: [ContactTab] = []
    private var buttons: [ContactTab: ContactTabButton] = [:]
    /// The tabs with something new: a gold dot on each.
    var dots: Set<ContactTab> = [] {
        didSet { if dots != oldValue { drawDots() } }
    }

    private static let words: [ContactTab: String] = [.chat: "Chat", .session: "Session", .guide: "Guide", .artifacts: "Artifacts"]
    private static let signs: [ContactTab: String] = [
        .chat: "bubble.left.and.bubble.right", .session: "terminal", .guide: "signpost.right", .artifacts: "photo.on.rectangle",
    ]
    /// An unlit tab's sign and word: the sheet's grey, 4.5 to 1 on the row's glass. The system's
    /// secondary colour came out at 3.2 there, too dim for words this small.
    static let unlit = UIColor(hexString: "AAB0BA")
    /// The lit tab's sign is the filled one.
    private static let litSigns: [ContactTab: String] = [
        .chat: "bubble.left.and.bubble.right.fill", .session: "terminal.fill", .guide: "signpost.right.fill",
        .artifacts: "photo.fill.on.rectangle.fill",
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        let glass: UIVisualEffectView
        if #available(iOS 26.0, *) {
            glass = UIVisualEffectView(effect: UIGlassEffect())
        } else {
            glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        }
        glass.layer.cornerRadius = Self.height / 2
        glass.layer.cornerCurve = .continuous
        glass.clipsToBounds = true
        // With the tint the capsule nearly loses its edge on a dark picture: a line gives it back.
        glass.layer.borderWidth = 1
        glass.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        // The glass alone is clear enough for a white picture behind it to wash the
        // unlit words out. The line to meet is 4.5 to 1 against the palest place behind
        // them: 45 percent gave 3.6 on a file's white icon, 60 about 4.8.
        let tint = UIView()
        tint.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        tint.isUserInteractionEnabled = false
        tint.frame = glass.contentView.bounds
        tint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        glass.contentView.addSubview(tint)

        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -4),
        ])
    }

    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows these tabs, in this order, with `current` marked as the one in front.
    func show(_ tabs: [ContactTab], current: ContactTab) {
        if tabs != shown {
            shown = tabs
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            buttons = [:]
            for tab in tabs {
                let button = ContactTabButton(configuration: .plain(), primaryAction: UIAction { [weak self] _ in self?.onSelect?(tab) })
                button.accessibilityLabel = Self.words[tab]
                button.accessibilityIdentifier = "tab-\(tab.rawValue)"
                buttons[tab] = button
                stack.addArrangedSubview(button)
            }
            drawDots()
        }
        for (tab, button) in buttons {
            let isOn = tab == current
            var configuration = UIButton.Configuration.plain()
            configuration.image = (isOn ? Self.litSigns[tab].flatMap { UIImage(systemName: $0) } : nil)
                ?? UIImage(systemName: Self.signs[tab] ?? "circle")
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            configuration.imagePlacement = .top
            configuration.imagePadding = 3
            configuration.title = Self.words[tab]
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 11, weight: isOn ? .semibold : .medium)
                return outgoing
            }
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 2)
            configuration.baseForegroundColor = isOn ? .label : Self.unlit
            configuration.background.backgroundColor = isOn ? UIColor.label.withAlphaComponent(0.15) : .clear
            configuration.background.cornerRadius = (Self.height - 8) / 2
            button.configuration = configuration
            button.accessibilityTraits = isOn ? [.button, .selected] : [.button]
        }
    }

    private func drawDots() {
        for (tab, button) in buttons {
            button.setDot(dots.contains(tab))
        }
    }
}

/// One tab's button: its word under its sign, and a gold dot when it holds something new.
private final class ContactTabButton: UIButton {
    private static let dotSide: CGFloat = 8
    private let dot = UIView()
    private var hasDot = false

    /// It fades in, and goes at once.
    func setDot(_ isNew: Bool) {
        guard isNew != hasDot else { return }
        hasDot = isNew
        accessibilityValue = isNew ? "New" : nil
        if dot.superview == nil {
            dot.backgroundColor = DcColors.primary
            dot.frame.size = CGSize(width: Self.dotSide, height: Self.dotSide)
            dot.layer.cornerRadius = Self.dotSide / 2
            dot.layer.zPosition = 1 // above the sign, which the button lays again as it likes
            dot.isUserInteractionEnabled = false
            dot.accessibilityIdentifier = "dot"
            dot.alpha = 0
            addSubview(dot)
            setNeedsLayout()
        }
        dot.layer.removeAllAnimations()
        if isNew, window != nil {
            UIView.animate(withDuration: 0.2) { self.dot.alpha = 1 }
        } else {
            dot.alpha = isNew ? 1 : 0
        }
    }

    /// The dot stands beside the sign, over neither it nor the word, and moves
    /// neither. It is placed from the sign's centre, not its corner: the signs
    /// differ in width, and this way every dot stands in one line.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard dot.superview != nil, let sign = imageView else { return }
        let middle = sign.convert(CGPoint(x: sign.bounds.midX, y: sign.bounds.midY), to: self)
        dot.center = CGPoint(x: middle.x + 19, y: middle.y - 9)
    }
}

/// The Guide tab of a chat that holds no guide yet: one button, which sends it.
final class GuideStartViewController: UIViewController {
    private let start: () -> Void

    init(start: @escaping () -> Void) {
        self.start = start
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear // the contact's backdrop shows through

        let words = UILabel()
        words.text = "No guide in this chat yet."
        words.font = .preferredFont(forTextStyle: .body)
        words.adjustsFontForContentSizeCategory = true
        words.textColor = .secondaryLabel
        words.textAlignment = .center
        words.numberOfLines = 0

        var configuration = UIButton.Configuration.filled()
        configuration.title = "Start the guide"
        configuration.baseForegroundColor = ContactTabsRow.ink
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
            return outgoing
        }
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 22)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.start() })
        button.accessibilityIdentifier = "start-the-guide"

        let stack = UIStackView(arrangedSubviews: [words, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -28),
        ])
    }
}

/// The Session tab of an agent whose chat holds no Session View yet: words alone.
/// The agent sends its Session View; nothing here can ask for one.
final class NoSessionViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear // the contact's backdrop shows through

        let words = UILabel()
        words.text = "No session to show yet."
        words.font = .preferredFont(forTextStyle: .body)
        words.adjustsFontForContentSizeCategory = true
        words.textColor = .secondaryLabel
        words.textAlignment = .center
        words.numberOfLines = 0
        words.accessibilityIdentifier = "no-session"
        words.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(words)
        NSLayoutConstraint.activate([
            words.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            words.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 28),
            words.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -28),
        ])
    }
}

/// The one call button: a gold circle with the soundwave on it, dark. A tap is
/// `ring`; a long press offers `menu`, what the header's phone offered. Disabled, it
/// is its sign alone, grey, and neither does a thing; VoiceOver says it is dimmed.
final class SoundwaveButton: UIButton {
    /// The grey sign: seen, and dimmer than any sign that does something.
    static let dim = UIColor(hexString: "6B7280")

    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            isContextMenuInteractionEnabled = isEnabled
            configuration = look()
        }
    }

    private let sign: UIImage

    private func look() -> UIButton.Configuration {
        var look = isEnabled ? UIButton.Configuration.filled() : .plain()
        look.image = sign
        look.cornerStyle = .capsule
        look.contentInsets = .zero
        if isEnabled {
            look.baseBackgroundColor = DcColors.primary
            look.baseForegroundColor = ContactTabsRow.ink
        } else {
            look.imageColorTransformer = UIConfigurationColorTransformer { _ in Self.dim } // the system's own dimming would be dimmer still
        }
        return look
    }

    init(sign: CGFloat, ring: @escaping () -> Void, menu: UIMenu?) {
        self.sign = Self.sign(side: sign)
        super.init(frame: .zero)
        configuration = look()
        addAction(UIAction { _ in ring() }, for: .primaryActionTriggered)
        self.menu = menu
        accessibilityIdentifier = "soundwave"
        accessibilityLabel = String.localized("start_call")
    }

    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The sheet's five bars, in a square of `side` points.
    static func sign(side: CGFloat) -> UIImage {
        let bars: [(x: CGFloat, top: CGFloat, bottom: CGFloat)] = [(3, 10.5, 13.5), (7.5, 7.5, 16.5), (12, 4, 20), (16.5, 7.5, 16.5), (21, 10.5, 13.5)]
        let unit = side / 24
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let path = UIBezierPath()
            for bar in bars {
                path.move(to: CGPoint(x: bar.x * unit, y: bar.top * unit))
                path.addLine(to: CGPoint(x: bar.x * unit, y: bar.bottom * unit))
            }
            path.lineWidth = 2.3 * unit
            path.lineCapStyle = .round
            UIColor.black.setStroke()
            path.stroke()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}

/// A touch that comes down, and nothing more: it takes no touch from the page under it,
/// and nothing can hold it back.
final class TouchDownRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .recognized
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

extension UIViewController {
    /// The contact's tabs this screen sits in, however deep, when it does.
    var contactTabs: ContactTabsViewController? {
        var up = parent
        while let here = up {
            if let tabs = here as? ContactTabsViewController { return tabs }
            up = here.parent
        }
        return nil
    }
}
