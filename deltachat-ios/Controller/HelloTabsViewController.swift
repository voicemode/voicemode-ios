import UIKit
import DcCore

/// The card that says hello to the tabs: the row itself in a picture, two
/// lines, and one button. `HelloTabs` says when it is due.
final class HelloTabsViewController: UIViewController {
    private let content = UIStackView()
    private var widthMeasured: CGFloat = 0
    private var contentBottom: NSLayoutConstraint?

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        guard let sheet = sheetPresentationController else { return }
        sheet.preferredCornerRadius = 38
        if #available(iOS 16.0, *) {
            // As tall as what is in it; with very large text, as tall as the screen gives, and it scrolls.
            sheet.detents = [.custom { [weak self] context in
                min(self?.contentHeight() ?? context.maximumDetentValue, context.maximumDetentValue)
            }]
        } else {
            sheet.detents = [.medium(), .large()]
        }
    }

    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark // as the row is, in every look of the app
        view.backgroundColor = UIColor(hexString: "161B22")

        let title = UILabel()
        title.text = "Say hello to tabs"
        title.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold))
        title.textColor = .white
        title.accessibilityTraits = .header

        let words = UILabel()
        words.text = "Session, Guide and Artifacts are one tap away, in each agent's chat."
        words.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16.5))
        words.textColor = UIColor(hexString: "B6BEC8")
        for label in [title, words] {
            label.adjustsFontForContentSizeCategory = true
            label.textAlignment = .center
            label.numberOfLines = 0
        }

        var look = UIButton.Configuration.filled()
        look.title = "Continue"
        look.baseBackgroundColor = UIColor(hexString: "F0F2F4")
        look.baseForegroundColor = ContactTabsRow.ink
        look.cornerStyle = .capsule
        look.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
            return outgoing
        }
        let button = UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        button.accessibilityIdentifier = "hello-continue"

        content.axis = .vertical
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(picture())
        content.addArrangedSubview(padded(title, sides: 34))
        content.addArrangedSubview(padded(words, sides: 34))
        content.addArrangedSubview(padded(button, sides: 24))
        content.setCustomSpacing(26, after: content.arrangedSubviews[0])
        content.setCustomSpacing(6, after: content.arrangedSubviews[1])
        content.setCustomSpacing(24, after: content.arrangedSubviews[2])

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        let bottom = content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -below)
        contentBottom = bottom
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            bottom,
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
        ])
    }

    /// Under the button: 34 points, the home bar's strip counted in.
    private var below: CGFloat { max(34, view.safeAreaInsets.bottom) }

    /// The sheet's height for all of it. A sheet adds the home bar's strip to what it is asked for.
    private func contentHeight() -> CGFloat {
        let fits = content.systemLayoutSizeFitting(CGSize(width: view.bounds.width, height: 0), withHorizontalFittingPriority: .required,
                                                   verticalFittingPriority: .fittingSizeLevel)
        return fits.height + below - view.safeAreaInsets.bottom
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.width != widthMeasured else { return }
        widthMeasured = view.bounds.width
        measureAgain()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        contentBottom?.constant = -below
        measureAgain()
    }

    /// The sheet asks for its height before it has its width and its strip: it asks again when they are known.
    private func measureAgain() {
        if #available(iOS 16.0, *) {
            DispatchQueue.main.async { [weak self] in self?.sheetPresentationController?.invalidateDetents() }
        }
    }

    private func padded(_ inner: UIView, sides: CGFloat) -> UIView {
        let outer = UIView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        outer.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: outer.topAnchor),
            inner.bottomAnchor.constraint(equalTo: outer.bottomAnchor),
            inner.leadingAnchor.constraint(equalTo: outer.leadingAnchor, constant: sides),
            inner.trailingAnchor.constraint(equalTo: outer.trailingAnchor, constant: -sides),
        ])
        return outer
    }

    /// The bottom of a phone with the row in it: the row of the app itself, all
    /// four tabs, since the words name them, whatever this contact has got yet.
    /// It takes no touch, and VoiceOver passes it by.
    private func picture() -> UIView {
        let ground = UIView()
        ground.backgroundColor = UIColor(hexString: "2A2410")
        ground.clipsToBounds = true
        ground.isUserInteractionEnabled = false
        ground.accessibilityElementsHidden = true
        let phone = UIView()
        phone.backgroundColor = UIColor(hexString: "0B0D11")
        phone.layer.cornerRadius = 40
        phone.layer.cornerCurve = .continuous
        phone.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        let row = ContactTabsRow()
        row.show(ContactTab.allCases, current: .chat)
        for part in [phone, row] {
            part.translatesAutoresizingMaskIntoConstraints = false
        }
        ground.addSubview(phone)
        phone.addSubview(row)
        NSLayoutConstraint.activate([
            ground.heightAnchor.constraint(equalToConstant: 212),
            phone.topAnchor.constraint(equalTo: ground.topAnchor),
            phone.heightAnchor.constraint(equalToConstant: 158),
            phone.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: 30),
            phone.trailingAnchor.constraint(equalTo: ground.trailingAnchor, constant: -30),
            row.topAnchor.constraint(equalTo: phone.topAnchor, constant: 64),
            row.heightAnchor.constraint(equalToConstant: ContactTabsRow.height),
            row.leadingAnchor.constraint(equalTo: phone.leadingAnchor, constant: 13),
            row.trailingAnchor.constraint(equalTo: phone.trailingAnchor, constant: -13),
        ])
        return ground
    }
}
