import Foundation
import Testing
@testable import DcCore
@testable import deltachat_ios

/// An invite at our address reaches the core at Delta's, and nothing else is changed on the way.
struct FmInviteTests {
    static let data = "0123456789ABCDEF0123456789ABCDEF01234567&v=3&i=abcdefghijkl&s=mnopqrstuvwx&a=al%40example.org&n=Al%20%23%20Bo"
    static let core = "https://i.delta.chat/#\(data)"

    @Test(arguments: [
        "https://i.voicemode.dev/#\(data)",
        "https://i.voicemode.dev#\(data)",
        "HTTPS://I.VoiceMode.dev/#\(data)",
        "https://i.voicemode.dev/%23\(data)",
        " https://i.voicemode.dev/#\(data)",
        "dev.voicemode.app.deeplink://invite#\(data)",
        "dev.voicemode.app.deeplink://invite/#\(data)",
        "dev.voicemode.app.deeplink://invite%23\(data)",
    ])
    func oursIsReadAsTheCores(link: String) throws {
        #expect(FmInvite.toCore(link) == Self.core)
        let url = try #require(URL(string: link.trimmingCharacters(in: .whitespaces)))
        #expect(url.isDeltaChatInvitation)
        #expect(FmInvite.toCore(url.absoluteString) == Self.core) // as the system hands it to us
    }

    @Test(arguments: [
        "https://i.voicemode.dev/",
        "https://i.voicemode.dev.example.org/#\(data)",
        "https://i.voicemode.dev@example.org/#\(data)",
        "https://example.org/?u=https://i.voicemode.dev/#\(data)",
        "https://i-voicemode.dev/#\(data)",
        "http://i.voicemode.dev/#\(data)",
        "dev.voicemode.app.deeplink://chat?accountId=1&chatId=12",
        "mailto:al@example.org",
    ])
    func anythingElseGoesThroughAsItIs(link: String) throws {
        #expect(FmInvite.toCore(link) == link)
        #expect(try !#require(URL(string: link)).isDeltaChatInvitation)
    }

    @Test func deltasOwnIsUntouched() throws {
        #expect(FmInvite.toCore(Self.core) == Self.core)
        #expect(try #require(URL(string: Self.core)).isDeltaChatInvitation)
    }

    @Test func whatAPersonSharesIsAtOurAddress() {
        #expect(FmInvite.toShared(Self.core) == "https://i.voicemode.dev/#\(Self.data)")
        #expect(FmInvite.toShared(Self.core, ours: false) == Self.core)
        #expect(FmInvite.toShared(Self.core, ours: true) == "https://i.voicemode.dev/#\(Self.data)")
        #expect(FmInvite.toShared("DCACCOUNT:x", ours: true) == "DCACCOUNT:x")
    }

    /// A tap that starts the app comes as an activity among its launch options, and nowhere else.
    @Test @MainActor func aTappedLinkThatLaunchesTheAppIsKept() throws {
        let tap = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        tap.webpageURL = try #require(URL(string: "https://i.voicemode.dev/#\(Self.data)"))
        let other = NSUserActivity(activityType: "dev.voicemode.app.other")
        #expect(SceneDelegate().launchActivity(in: [other, tap]) === tap)
        #expect(SceneDelegate().launchActivity(in: [other]) == nil)
    }
}

/// The same, asked of the core itself. In DcTests' suite, since they share the accounts.
extension DcTests {
    @Test(arguments: ["https://i.voicemode.dev/#", "dev.voicemode.app.deeplink://invite#"])
    func theCoreTakesAnInviteOfOurs(start: String) {
        let theirs = context.checkQR(qrCode: FmInviteTests.core)
        #expect(Int32(theirs.state) == DC_QR_ASK_VERIFYCONTACT)
        let ours = context.checkQR(qrCode: start + FmInviteTests.data)
        #expect(Int32(ours.state) == DC_QR_ASK_VERIFYCONTACT)
        #expect(ours.id == theirs.id)
        #expect(context.getContact(id: ours.id).displayName == "Al # Bo")
        #expect(context.joinSecurejoin(qrCode: start + FmInviteTests.data) != 0)
    }

    /// A phone's camera opens what the picture holds, so it holds what is shared. Not asked of my own invite:
    /// the core makes a new one at each call.
    @Test func thePictureOfAnInviteHoldsTheLinkIShare() throws {
        let theirs = try #require(context.createQRSVG(for: FmInviteTests.core))
        let ours = try #require(context.createQRSVG(for: "https://i.voicemode.dev/#\(FmInviteTests.data)"))
        #expect(theirs != ours)
        #expect(context.inviteQrSVG(for: FmInviteTests.core, ours: true) == ours)
        #expect(context.inviteQrSVG(for: FmInviteTests.core) == (FmInvite.shareOurs ? ours : theirs))
        #expect(context.getSecurejoinQrSVG(chatId: 0) != nil)
    }

    @Test func myOwnInviteAtOurAddressIsWithdrawnAndRevived() throws {
        let mine = FmInvite.toShared(try #require(context.getSecurejoinQr(chatId: 0)), ours: true)
        #expect(mine.hasPrefix("https://i.voicemode.dev/#"))
        #expect(Int32(context.checkQR(qrCode: mine).state) == DC_QR_WITHDRAW_VERIFYCONTACT)
        #expect(context.setConfigFromQR(qrCode: mine))
        #expect(Int32(context.checkQR(qrCode: mine).state) == DC_QR_REVIVE_VERIFYCONTACT)
    }
}
