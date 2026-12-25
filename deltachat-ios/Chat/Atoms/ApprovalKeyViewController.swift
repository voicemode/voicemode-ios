import DcCore
import UIKit

/// This phone's approval key, its public half: sent once, so that approvals from this phone count.
/// Showing it signs nothing and asks for no face.
final class ApprovalKeyViewController: UIViewController {
    /// What the phone says of its key when asked.
    enum Reading {
        /// One read: what is shown is the fingerprint of the line that is sent.
        case key(line: String, fingerprint: String)
        /// There is one, and it didn't open. It may the next time.
        case unusable
        case none

        static func now() -> Reading {
            if let line = try? ApprovalKey.publicLine(), let fingerprint = try? ApprovalKey.fingerprint() { return .key(line: line, fingerprint: fingerprint) }
            return ApprovalKey.isUnusable ? .unusable : .none
        }
    }

    private let onSend: (String) -> Void
    private let read: () -> Reading
    private var reading = Reading.none
    /// A new key must go on the owner's list again, so it is offered only once the old one has failed twice.
    private var hasTriedAgain = false

    private lazy var about = text(.preferredFont(forTextStyle: .body), DcColors.defaultTextColor, "")
    private lazy var fingerprint: UILabel = {
        let mono = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        let label = text(mono, DcColors.secondaryTextColor, "")
        label.lineBreakMode = .byCharWrapping
        return label
    }()

    private lazy var send: UIButton = {
        var gold = UIButton.Configuration.filled()
        gold.baseBackgroundColor = DcColors.primary
        gold.baseForegroundColor = .black
        gold.buttonSize = .large
        return UIButton(configuration: gold, primaryAction: UIAction { [weak self] _ in self?.act() })
    }()

    /// `onSend` gets the key as one OpenSSH line, and puts it in the chat this was opened from.
    init(read: @escaping () -> Reading = Reading.now, onSend: @escaping (String) -> Void) {
        self.read = read
        self.onSend = onSend
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func text(_ font: UIFont, _ color: UIColor, _ words: String) -> UILabel {
        let label = UILabel()
        label.font = font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        label.text = words
        return label
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DcColors.profileCellBackgroundColor

        let title = text(.preferredFont(forTextStyle: .title2), DcColors.defaultTextColor, "This phone's approval key")
        title.accessibilityTraits = .header
        reading = read()
        show()

        var plain = UIButton.Configuration.plain()
        plain.title = "Close"
        plain.baseForegroundColor = DcColors.defaultTextColor
        plain.buttonSize = .large
        let close = UIButton(configuration: plain, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })

        let words = UIStackView(arrangedSubviews: [title, about, fingerprint])
        words.axis = .vertical
        words.spacing = 16
        words.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.addSubview(words)
        let all = UIStackView(arrangedSubviews: [scroll, send, close])
        all.axis = .vertical
        all.spacing = 8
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

    private func show() {
        switch reading {
        case .key(_, let print):
            about.text = "Send this once so your approvals count. It can't sign anything by itself."
            fingerprint.text = print
            send.configuration?.title = "Send to this chat"
        case .unusable:
            about.text = hasTriedAgain ? "This phone still can't use its key. You can make a new one, which must go on your list again." : "This phone can't use its key just now."
            fingerprint.text = nil
            send.configuration?.title = hasTriedAgain ? "Make and send a new key" : "Try again"
        case .none:
            about.text = "This phone can't make a key. Is Face ID set up?"
            fingerprint.text = nil
        }
        if case .none = reading { send.isHidden = true } else { send.isHidden = false }
    }

    private func act() {
        if case .unusable = reading {
            if hasTriedAgain { ApprovalKey.startAgain() }
            let isNew = hasTriedAgain
            hasTriedAgain = true
            reading = read()
            show()
            UIAccessibility.post(notification: .announcement, argument: about.text)
            guard isNew else { return }
        }
        guard case .key(let line, _) = reading else { return }
        dismiss(animated: true)
        onSend(line)
    }
}
