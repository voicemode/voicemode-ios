import UIKit

class CallWindow: UIWindow {
    /// fm: the call screen comes up: a call placed from any button, or one answered.
    /// It is a window of its own, so no screen under it hears that it is covered.
    static let comesUp = Notification.Name("CallWindowComesUp")

    static var shared: CallWindow? {
        (UIApplication.shared.delegate as? AppDelegate)?.callWindow
    }

    weak var callViewController: CallViewController?

    override var isHidden: Bool {
        didSet {
            isUserInteractionEnabled = !isHidden
        }
    }
    
    override var rootViewController: UIViewController? {
        willSet {
            // a notice left open on a call's screen would show over the next call
            rootViewController?.dismiss(animated: false)
        }
    }

    override init(windowScene: UIWindowScene) {
        super.init(windowScene: windowScene)
        rootViewController = UIViewController()
        // Required to show above input accessory view
        windowLevel = .alert
        makeKeyAndVisible()
        isHidden = true
    }
    
    @available(*, unavailable) required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func showCallUI(for call: DcCall) {
        if callViewController?.call.uuid != call.uuid {
            let new = CallViewController(call: call)
            rootViewController = new
            callViewController = new
        }
        showCallUI()
    }

    /// Show call UI for current call
    func showCallUI() {
        guard callViewController?.call.uuid != nil else { return }
        NotificationCenter.default.post(name: Self.comesUp, object: nil)
        isHidden = false
        makeKey() // This makes sure the keyboard hides
    }

    func hideCallUI() {
        isHidden = true
        UIApplication.shared.delegate?.window??.makeKey()
    }

    func quitCallUI() {
        // a call-ended event can come for a call this phone never showed
        let callWasShown = rootViewController is CallViewController
        hideCallUI()
        rootViewController = UIViewController()
        if callWasShown {
            StartCallIntentHandler.askForSiriAfterCall()
        }
    }
}
