import Foundation
import Testing
import UIKit
@testable import DcCore
@testable import deltachat_ios

/// The store knows the app by a version of its own. Delta Chat's version is
/// the core's, and Settings says it in the credit under the app's. In
/// `DcTests`, for its account.
extension DcTests {
    static var appVersion: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }

    @Test func theAppsVersionIsItsOwnAndEveryExtensionHasIt() throws {
        let app = try #require(Self.appVersion)
        #expect(app != context.getConfig("sys.version"))
        let folder = try #require(Bundle.main.builtInPlugInsURL)
        let parts = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "appex" }
        #expect(parts.count == 3) // notifications, sharing, the widget
        for part in parts {
            #expect(Bundle(url: part)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == app)
        }
    }

    @Test @MainActor func settingsSaysTheAppsVersionAndDeltaChatsUnderIt() throws {
        #expect(DcAccounts.shared.select(id: context.id))
        let app = try #require(Self.appVersion)
        let delta = try #require(context.getConfig("sys.version"))
        let settings = SettingsViewController(dcAccounts: DcAccounts.shared)
        let last = settings.numberOfSections(in: settings.tableView) - 1
        let footer = try #require(settings.tableView(settings.tableView, titleForFooterInSection: last))
        #expect(footer.hasPrefix("VoiceMode v\(app)"))
        #expect(footer.contains("Built on Delta Chat \(delta) by merlinux GmbH"))
    }

    @Test func theCreditStandsWithoutANumber() {
        #expect(SettingsViewController.fmCredit(delta: nil).hasPrefix("Built on Delta Chat by merlinux GmbH"))
    }
}
