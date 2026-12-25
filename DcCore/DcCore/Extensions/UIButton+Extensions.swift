import UIKit

public extension UIButton {
    private func applyStyle(_ config: UIButton.Configuration) {
        var config = config
        config.cornerStyle = .capsule
        config.buttonSize = .medium
        configuration = config
    }

    func primaryCapsule() {
        var config = UIButton.Configuration.filled()
        config.baseForegroundColor = .black // fm: ink on gold, 11:1
        applyStyle(config)
    }

    func secondaryCapsule() {
        var config = UIButton.Configuration.bordered()
        config.baseForegroundColor = UIColor(hexString: "b8c0c8") // fm: soft, not white
        applyStyle(config)
    }
}
