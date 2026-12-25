import DcCore
import UIKit

/// What a chat message's file is, if it is an atom this app can act on.
enum AtomCard {
    case request(AtomMail, StartRequest)
    /// Changed since its asker signed it. Shown, never signed.
    case broken
    /// It may be a good request, but in a form this app can't show whole.
    case unshowable
    /// The approval this phone sent.
    case approved(title: String)

    /// The short list of types this app can act on. Any other atom stays a file.
    private static let actsOn: Set<String> = ["start"]
    private static var seen: [String: AtomCard] = [:]

    init?(message: DcMsg) {
        guard message.type == DC_MSG_FILE, message.downloadState == DC_DOWNLOAD_DONE,
              let url = message.fileURL, url.pathExtension.lowercased() == "eml", message.filesize <= AtomMail.maxBytes else { return nil }
        // a forward keeps the file's path, so whose message it is belongs in the key
        let key = (message.isFromCurrentSender ? "out " : "in ") + url.path
        if let known = Self.seen[key] { self = known; return }
        guard let raw = try? Data(contentsOf: url) else { return nil }
        if message.isFromCurrentSender {
            guard let title = AtomMail.approvalTitle(raw: raw) else { return nil }
            self = .approved(title: title)
        } else {
            do {
                let atom = try AtomMail(raw: raw)
                guard Self.actsOn.contains(atom.type) else { return nil }
                guard let start = StartRequest(body: atom.body) else { throw AtomMail.Refusal.unreadable("a line this app doesn't know") }
                self = .request(atom, start)
            } catch AtomMail.Refusal.notAnAtom {
                return nil
            } catch AtomMail.Refusal.badSignature {
                self = .broken
            } catch {
                self = .unshowable
            }
        }
        Self.seen[key] = self
    }

    /// Only from someone the person already talks to, alone, over an encrypted chat; and only in the chat it came to:
    /// a saved or forwarded copy would send the answer to the wrong place.
    static func canBeAnswered(_ message: DcMsg, in chat: DcChat, _ dcContext: DcContext) -> Bool {
        !message.isFromCurrentSender && chat.getContactIds(dcContext) == [message.fromContactId]
            && !chat.isMultiUser && !chat.isContactRequest && chat.canSend && !message.showEnvelope()
    }
}

/// What was answered on this phone, so the card can say so. A note, never a proof.
enum AtomAnswers {
    enum Answer: String { case approved, declined }
    private static let store = "atom_answers"

    static subscript(_ id: String) -> Answer? {
        get { (UserDefaults.standard.dictionary(forKey: store)?[id] as? String).flatMap(Answer.init) }
        set {
            var all = UserDefaults.standard.dictionary(forKey: store) ?? [:]
            all[id] = newValue?.rawValue
            UserDefaults.standard.set(all, forKey: store)
        }
    }
}

final class AtomRequestCell: BaseMessageCell, ReusableCell {
    static let reuseIdentifier = "AtomRequestCell"

    private lazy var kindLabel = label(.footnote, DcColors.incomingMessageSecondaryTextColor)
    private lazy var titleLabel = label(.headline, DcColors.defaultTextColor)
    private lazy var signerLabel = label(.subheadline, DcColors.incomingMessageSecondaryTextColor)

    private func label(_ style: UIFont.TextStyle, _ color: UIColor) -> UILabel {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        return label
    }

    override func setupSubviews() {
        super.setupSubviews()
        let stack = UIStackView(arrangedSubviews: [kindLabel, titleLabel, signerLabel])
        stack.axis = .vertical
        stack.spacing = 4
        stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).withPriority(.defaultHigh).isActive = true
        mainContentView.addArrangedSubview(stack)
        mainContentView.addArrangedSubview(messageLabel)
        mainContentViewHorizontalPadding = 12
    }

    override func update(dcContext: DcContext, msg: DcMsg, messageStyle: UIRectCorner, showAvatar: Bool, showName: Bool, showViewCount: Bool, searchText: String? = nil, highlight: Bool) {
        messageLabel.text = msg.text
        messageLabel.isHidden = msg.text?.isEmpty ?? true
        var button: String?
        switch AtomCard(message: msg) {
        case .request(let atom, let start):
            let answer = AtomAnswers[atom.fingerprint]
            let chat = dcContext.getChat(chatId: msg.chatId)
            let canAnswer = AtomCard.canBeAnswered(msg, in: chat, dcContext)
            let isOpen = answer == nil && canAnswer && !start.hasExpired
            let key = isOpen ? KeyInChat(chat: chat, dcContext) : .counts
            switch answer {
            case .approved: kindLabel.text = "You approved this"
            case .declined: kindLabel.text = "You didn't approve this"
            case nil where !isOpen: kindLabel.text = start.hasExpired ? "Too late to approve" : "Can't be approved here"
            case nil:
                switch key {
                case .notSent: kindLabel.text = "Send this phone's key first"
                case .waiting: kindLabel.text = "Waiting for your key to go on your list"
                case .counts: kindLabel.text = "Asks for your approval"
                }
            }
            titleLabel.text = start.headline
            // Delta checked who sent it here. The atom's own From is a claim this phone can't check.
            signerLabel.text = "From \(dcContext.getContact(id: msg.fromContactId).displayName)"
            button = answer != nil ? "Read again" : !isOpen || key == .waiting ? "Read" : key == .notSent ? "Read and set up" : "Read and approve"
        case .broken:
            kindLabel.text = "Can't be approved"
            titleLabel.text = msg.filename
            signerLabel.text = "Its signature doesn't match its words. It was changed or damaged."
        case .unshowable:
            kindLabel.text = "Can't be approved here"
            titleLabel.text = msg.filename
            signerLabel.text = "This app can't show all of it, so it won't ask you to sign it."
        case .approved(let title):
            kindLabel.text = "Signed with Face ID"
            titleLabel.text = title
            signerLabel.text = nil
        case nil:
            kindLabel.text = nil
            titleLabel.text = msg.filename
            signerLabel.text = nil
        }
        signerLabel.isHidden = signerLabel.text == nil
        a11yDcType = [kindLabel.text, titleLabel.text, signerLabel.text].compactMap { $0 }.joined(separator: ", ")
        super.update(dcContext: dcContext, msg: msg, messageStyle: messageStyle, showAvatar: showAvatar, showName: showName,
                     showViewCount: showViewCount, searchText: searchText, highlight: highlight)
        if let button {
            actionButton.setTitle(button, for: .normal)
            actionButton.accessibilityLabel = button // the base cell calls it "Show Full Message"
            isActionButtonHidden = false
        }
    }
}
