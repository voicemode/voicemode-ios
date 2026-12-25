import DcCore
import UIKit

/// The whole request, drawn from the words that will be signed. It stays up behind Face ID.
final class ApproveViewController: UIViewController {
    /// Whether it can be approved here and now, and if not, why.
    enum Standing { case open, approved, tooLate, wrongChat }

    private let atom: AtomMail
    private let sender: String
    private let start: StartRequest
    private let standing: Standing
    private var mayApprove: Bool { standing == .open }
    /// Approved here, and it could still count: a no may have come back. It counts once however often it is signed.
    private let maySignAgain: Bool
    private var maySign: Bool { mayApprove || maySignAgain }
    /// Asked anew each time: the tick may come while the sheet is up.
    private let keyInChat: () -> KeyInChat
    private var key = KeyInChat.notSent
    private var keyObserver: NSObjectProtocol?
    /// The signature, or nil for a no. Swiping the sheet away is neither.
    /// Returns false when the answer was not sent.
    private let onAnswer: (String?) -> Bool
    /// Returns false when the key was not sent.
    private let onSendKey: (String) -> Bool

    private let scroll = UIScrollView()
    private lazy var signedBox = signedLines()
    private var isUp = false
    private var hasReadAll = false
    private var isAsking = false

    private lazy var status: UILabel = {
        let label = text(.subheadline, DcColors.defaultTextColor, nil)
        label.textAlignment = .center
        label.isHidden = true
        return label
    }()

    /// Why it can't be approved yet, while the key is not known to count here.
    private lazy var keyLabel: UILabel = {
        let label = text(.subheadline, DcColors.defaultTextColor, nil)
        label.textAlignment = .center
        return label
    }()

    /// Sends the key while this chat hasn't had it, and approves once it counts.
    private lazy var approveButton: UIButton = {
        var look = mayApprove ? UIButton.Configuration.filled() : .plain()
        if mayApprove { look.baseBackgroundColor = DcColors.primary }
        look.baseForegroundColor = mayApprove ? .black : DcColors.defaultTextColor
        look.buttonSize = .large
        return UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            switch key {
            case .notSent: sendKey()
            case .waiting: break
            case .counts: approve()
            }
        })
    }()

    /// The way out if the tick is lost: a hint for the screen must never lock anyone out.
    private lazy var sendAgainButton = plainButton("Send the key again") { [weak self] in self?.sendKey() }

    private lazy var closeButton: UIButton = {
        var look = UIButton.Configuration.plain()
        look.title = mayApprove ? "Don't approve" : "Close"
        look.baseForegroundColor = DcColors.defaultTextColor
        look.buttonSize = .large
        return UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            guard mayApprove else { return dismiss(animated: true) }
            finish(with: nil)
        })
    }()

    /// Shown only after a signature failed although the face matched. Never made silently: a new key
    /// counts for nothing until it is on the owner's list.
    private lazy var newKeyButton: UIButton = {
        let button = plainButton("Make a new key") { [weak self] in
            ApprovalKey.startAgain()
            self?.newKeyButton.isHidden = true
            self?.status.isHidden = true
            self?.updateKey()
            self?.showKey()
        }
        button.isHidden = true
        return button
    }()

    init(atom: AtomMail, sender: String, start: StartRequest, standing: Standing, maySignAgain: Bool, keyInChat: @escaping () -> KeyInChat,
         onAnswer: @escaping (String?) -> Bool, onSendKey: @escaping (String) -> Bool) {
        self.atom = atom
        self.sender = sender
        self.standing = standing
        self.maySignAgain = maySignAgain
        self.keyInChat = keyInChat
        self.start = start
        self.onAnswer = onAnswer
        self.onSendKey = onSendKey
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { keyObserver.map(NotificationCenter.default.removeObserver) }

    private func text(_ style: UIFont.TextStyle, _ color: UIColor, _ words: String?) -> UILabel {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        label.text = words
        return label
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DcColors.profileCellBackgroundColor

        let title = text(.title1, DcColors.defaultTextColor, start.headline)
        title.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 28, weight: .bold))
        title.accessibilityTraits = .header
        let words = UIStackView(arrangedSubviews: [
            title,
            text(.body, DcColors.defaultTextColor, standingText),
            signedBox,
            text(.footnote, DcColors.secondaryTextColor, """
            \(sender) sent this in the chat, titled “\(atom.title)”. Its words are unchanged since they were signed.
            It says it was written by \(atom.from), which this phone can't check.
            """),
        ])
        if maySign {
            let key = plainButton("This phone's approval key") { [weak self] in self?.showKey() }
            key.contentHorizontalAlignment = .leading
            key.configuration?.contentInsets.leading = 0
            words.addArrangedSubview(key)
        }
        words.axis = .vertical
        words.spacing = 16
        words.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(words)
        scroll.delegate = self

        let all = UIStackView(arrangedSubviews: [scroll, keyLabel, status, newKeyButton, approveButton, sendAgainButton, closeButton])
        approveButton.isHidden = !maySign
        keyObserver = NotificationCenter.default.addObserver(forName: Event.messageReadDeliveredFailedReaction, object: nil, queue: .main) { [weak self] _ in
            self?.updateKey()
        }
        updateKey()
        all.axis = .vertical
        all.spacing = 8
        all.setCustomSpacing(16, after: scroll)
        all.setCustomSpacing(14, after: keyLabel)
        all.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(all)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            words.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            words.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            words.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            words.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            words.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            all.topAnchor.constraint(equalTo: safe.topAnchor, constant: 32),
            all.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            all.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
            all.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
        ])
    }

    private func plainButton(_ title: String, _ action: @escaping () -> Void) -> UIButton {
        var look = UIButton.Configuration.plain()
        look.title = title
        return UIButton(configuration: look, primaryAction: UIAction { _ in action() })
    }

    private var standingText: String {
        switch standing {
        case .open: "Your approval counts once, until \(start.expiresText)."
        case .approved: "You approved this. It counts once."
        case .tooLate: "It's too late to approve this. It ended \(start.expiresText)."
        case .wrongChat: "It can't be approved here, only in your own encrypted chat with the one who asked."
        }
    }

    private func showKey() {
        present(ApprovalKeyViewController { [weak self] line in self?.send(line) }, animated: true)
    }

    /// One tap, no face. When there is no key to send, the key's own screen says why.
    private func sendKey() {
        guard let line = try? ApprovalKey.publicLine() else { return showKey() }
        send(line)
    }

    private func send(_ line: String) {
        status.isHidden = true
        if !onSendKey(line) { say("Your key was not sent. Try again.") }
        updateKey()
    }

    /// With the fingerprint, to hold beside the one the owner's computer prints.
    private func waitingText() -> NSAttributedString {
        let mono = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 12, weight: .regular))
        let whole = NSMutableAttributedString(string: "Your key is sent. You can approve once it's on your list.\n",
                                              attributes: [.font: UIFont.preferredFont(forTextStyle: .subheadline), .foregroundColor: DcColors.defaultTextColor])
        let wrap = NSMutableParagraphStyle()
        wrap.lineBreakMode = .byCharWrapping
        wrap.alignment = .center
        wrap.paragraphSpacingBefore = 6
        whole.append(NSAttributedString(string: (try? ApprovalKey.fingerprint()) ?? "",
                                        attributes: [.font: mono, .foregroundColor: DcColors.secondaryTextColor, .paragraphStyle: wrap]))
        return whole
    }

    private func updateKey() {
        let before = key
        key = maySign ? keyInChat() : .notSent
        switch key {
        case .notSent: keyLabel.text = "This chat doesn't have this phone's approval key yet. Send it, and approve once it's on your list."
        case .waiting: keyLabel.attributedText = waitingText()
        case .counts: keyLabel.text = nil
        }
        keyLabel.isHidden = !maySign || key == .counts
        sendAgainButton.isHidden = !maySign || key != .waiting
        updateApproveButton()
        if isUp, before != key, key == .counts { UIAccessibility.post(notification: .announcement, argument: "Your key is on your list. You can approve.") }
    }

    /// Every signed line, as it was signed: nothing left out, nothing reworded.
    private func signedLines() -> UIView {
        let rows = start.lines.map { line -> UIView in
            let key = text(.subheadline, DcColors.secondaryTextColor, line.key)
            let value = text(.subheadline, DcColors.defaultTextColor, line.value)
            value.lineBreakMode = .byCharWrapping
            let row = UIStackView(arrangedSubviews: [key, value])
            row.alignment = .firstBaseline
            row.spacing = 12
            key.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: 0.24).isActive = true
            row.isAccessibilityElement = true
            row.accessibilityLabel = "\(line.key): \(line.value)"
            return row
        }
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = 10
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.backgroundColor = DcColors.defaultBackgroundColor
        stack.layer.cornerRadius = 12
        return stack
    }

    /// While Face ID asks, the sheet can't be closed: the words stay up until there is an answer.
    private func setAsking(_ asking: Bool) {
        isAsking = asking
        isModalInPresentation = asking
        closeButton.isEnabled = !asking
        updateApproveButton()
    }

    private func updateApproveButton() {
        switch key {
        case .notSent:
            approveButton.isEnabled = !isAsking
            approveButton.configuration?.title = "Send this phone's key"
        case .waiting:
            approveButton.isEnabled = false
            approveButton.configuration?.title = "Waiting for your list"
        case .counts:
            approveButton.isEnabled = hasReadAll && !isAsking
            approveButton.configuration?.title = isUp && !hasReadAll ? "Scroll down to read it all" : mayApprove ? "Approve with Face ID" : "Sign again"
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isUp = true
        view.layoutIfNeeded()
        noteWhatHasShown()
        updateApproveButton()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        noteWhatHasShown()
    }

    /// It can be approved once the last signed line has been on the screen. Measured only when the sheet is up,
    /// with the inner views laid out: this runs before theirs is done.
    private func noteWhatHasShown() {
        guard isUp, !hasReadAll else { return }
        scroll.superview?.layoutIfNeeded()
        guard scroll.bounds.height > 0, signedBox.bounds.height > 0,
              signedBox.convert(signedBox.bounds, to: scroll).maxY <= scroll.bounds.maxY + 1 else { return }
        hasReadAll = true
        updateApproveButton() // only on the change: a new title asks for another layout
    }

    private func say(_ words: String) {
        status.text = words
        status.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: words)
    }

    /// Sends the answer, once. The sheet goes only when it was sent.
    private func finish(with signature: String?) {
        setAsking(true)
        if onAnswer(signature) { return dismiss(animated: true) }
        setAsking(false)
        say("Your answer was not sent. Try again.")
    }

    private func approve() {
        guard !start.hasExpired else {
            hasReadAll = false
            approveButton.isHidden = true
            return say("It's too late to approve this. It ended \(start.expiresText).")
        }
        setAsking(true)
        status.isHidden = true
        Task { @MainActor in
            do {
                let signature = try await ApprovalKey.sign(atom.signedText, reason: "Approve: \(start.headline)")
                finish(with: signature)
            } catch {
                newKeyButton.isHidden = (error as? ApprovalKey.Failure) != .keyEnded
                setAsking(false)
                say((error as? ApprovalKey.Failure)?.errorDescription ?? "Not signed. You can try again.")
            }
        }
    }
}

extension ApproveViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { noteWhatHasShown() }
}
