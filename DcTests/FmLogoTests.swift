import Foundation
import Testing
import Vision
@testable import DcCore
@testable import deltachat_ios

/// Delta Chat's logo, which the core draws, in no picture of ours. In DcTests' suite, since they share the accounts.
extension DcTests {
    @Test func aCodeIsPlainAndHoldsWhatItHeld() throws {
        let cString = try #require(dc_create_qr_svg(FmInviteTests.core))
        defer { dc_str_unref(cString) }
        let theirs = String(cString: cString)
        #expect(theirs.contains("scale(2)")) // the core still lays its logo there: else withoutLogo can go
        let ours = try #require(context.createQRSVG(for: FmInviteTests.core))
        #expect(theirs.components(separatedBy: "<path").count == 5) // the code, and three of the logo
        #expect(ours.components(separatedBy: "<path").count == 2) // the code alone
        #expect(ours.hasSuffix("</g></svg>"))
        #expect(theirs.hasPrefix(String(ours.dropLast("</svg>".count)))) // nothing before the logo is touched
        #expect(DcContext.withoutLogo(ours) == ours)
    }

    @Test func aNewProfileIsNotSentTheCoresPhotograph() {
        // `context` came from DcAccounts.add(): the core takes the label as sent, so a second message is refused
        let photo = context.newMessage(viewType: DC_MSG_TEXT)
        photo.text = "the photograph"
        #expect(context.addDeviceMessage(label: "core-welcome-image", msg: photo) == 0)
        #expect(context.addDeviceMessage(label: "another", msg: photo) != 0)
    }
}
