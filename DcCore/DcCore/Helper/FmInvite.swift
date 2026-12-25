import Foundation

/// fm: invites at our own address, i.voicemode.dev. The core writes and reads invites at Delta Chat's address
/// alone, and we leave the core as it is: what a person taps, pastes or scans is turned into Delta's before the
/// core sees it (DcContext), and what a person shares can be turned into ours.
/// The desktop app's twin is packages/shared/fmInvite.ts: change both together.
public enum FmInvite {
    static let address = "https://i.voicemode.dev/#"
    static let coreAddress = "https://i.delta.chat/#"

    /// On since the page answers at our address. A person without the app lands on Delta Chat's page otherwise, and gets their app.
    public static let shareOurs = true

    /// Our address, or the scheme the invite page's button opens; a browser may hand the button's # on as %23.
    private static let ours = #"^\s*(?:https://i\.voicemode\.dev/?|dev\.voicemode\.app\.deeplink://invite/?)(?:#|%23)"#

    public static func isOurs(_ text: String) -> Bool {
        text.range(of: ours, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// An invite at our address, or from our page's button, as the core reads it; any other text as it is.
    public static func toCore(_ text: String) -> String {
        text.replacingOccurrences(of: ours, with: coreAddress, options: [.regularExpression, .caseInsensitive])
    }

    /// The core's invite link, as a person shares it.
    public static func toShared(_ link: String, ours: Bool = shareOurs) -> String {
        ours && link.hasPrefix(coreAddress) ? address + link.dropFirst(coreAddress.count) : link
    }
}
