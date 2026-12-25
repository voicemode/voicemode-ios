import XCTest
@testable import DcCore

// Disable line length because it triggers when using "record steps"
// swiftlint:disable superfluous_disable_command line_length

let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
let dc = XCUIApplication()
let transport = URL(string: "ci-chatmail.testrun.org")!
let sharedResources = URL(string: ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"]!)!

final class DcUITests: XCTestCase {

    override func setUpWithError() throws {
        localizationBundle = Bundle(for: type(of: self))
        continueAfterFailure = false
        dc.launchArguments = ["-fm_said_hello_to_tabs", "YES"] // no card over a test's contact
        DcAccounts.shared.sharedDbLocation = DcAccounts.simulatorDBLocation() ?? {
            // The simulatorDB can't be located if the app was never launched.
            dc.launch()
            return DcAccounts.simulatorDBLocation()
        }() ?? {
            XCTFail("Failed to find simulator database")
            return nil
        }()
    }

    override func tearDownWithError() throws {
        DcAccounts.shared.opened { $0.removeTestProfiles() }
    }

    @MainActor func testOnBoarding() throws {
        DcAccounts.shared.opened {
            $0.selectUnconfiguredProfile()
        }
        dc.launch()
        dc.buttons[.localized("onboarding_create_instant_account")].tap()
        dc.typeText("Onboarding Test")
        dc.buttons[.localized("instant_onboarding_create")].tap()
        XCTAssert(dc.staticTexts[.localized("device_talk")].waitForExistence(timeout: 3))
        XCTAssert(dc.staticTexts[.localized("saved_messages")].waitForExistence(timeout: 3))
    }

    @MainActor func testDeletingProfile() throws {
        let dcContext = DcAccounts.shared.opened {
            $0.selectConfiguredProfile(online: false)
        }
        dc.launch()
        dc.buttons[.localized("switch_account")].tap()
        dc.staticTexts[dcContext.displayname!].press(forDuration: 1)
        dc.buttons[.localized("delete")].tap()
        springboard.typeText("1\n")
        dc.buttons[.localized("delete_account")].tap()
        XCTAssert(dc.staticTexts[dcContext.displayname!].waitForNonExistence(timeout: 3))
        XCTAssert(dc.staticTexts[.localized("welcome_desktop")].waitForExistence(timeout: 3))
    }

    @MainActor func testCreatingBackup() throws {
        DcAccounts.shared.opened {
            $0.selectConfiguredProfile(online: false)
        }
        dc.launch()
        dc.buttons[.localized("menu_more_options")].tap()
        dc.buttons[.localized("menu_settings")].tap()
        dc.cells.staticTexts[.localized("pref_chats")].tap()
        dc.cells.staticTexts[.localized("export_backup_desktop")].tap()
        springboard.typeText("1\n")
        XCTAssert(dc.buttons[.localized("pref_backup_export_this")].wait(for: \.isHittable, toEqual: true, timeout: 3))
        dc.buttons[.localized("pref_backup_export_this")].tap()
        XCTAssert(dc.staticTexts[containing: .localized("backup_successful_explain_ios")].waitForExistence(timeout: 5))

        // Remove backup file
        for case let url as URL in FileManager.default.enumerator(
            at: sharedResources, includingPropertiesForKeys: nil
        ) ?? .init() where url.lastPathComponent.hasPrefix("delta-chat-backup-") {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// fm: the soundwave is one tap from a call, so a tap meant for something
    /// else must ring nobody. It keeps its place at the message box's right end,
    /// gold with an empty box and grey with something to send, the keyboard up or
    /// down. Send comes in the microphone's place, so a double tap on Send finds
    /// neither a call nor the voice recorder. The known-bad rows: the gold one,
    /// tapped for itself, does ring; the microphone does open the recorder.
    @MainActor func testSoundwaveRingsOnlyOnATapMeantForIt() throws {
        // the guide the app under test carries, from the tree this file is built from
        let guide = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "deltachat-ios/Assets/guide.xdc")
        let card = URL(fileURLWithPath: sharedResources.path).appending(path: "soundwave-\(UUID().uuidString).vcf")
        DcAccounts.shared.opened { accounts in
            func profile(_ name: String) -> DcContext {
                let profile = accounts.selectUnconfiguredProfile()
                profile.addPseudoTransport(addr: name.lowercased() + "@soundwave.example")
                profile.setConfig("configured_addr", name.lowercased() + "@soundwave.example")
                profile.setConfigBool("bcc_self", false)
                profile.setConfig("displayname", name)
                return profile
            }
            let callee = profile("Wavecallee")
            do { try callee.makeVCard(contactIds: [1])?.write(to: card) } catch { XCTFail("no card: \(error)") } // 1: DC_CONTACT_ID_SELF
            let caller = profile("Wavecaller")
            guard let contact = caller.importVcard(path: card.path)?.first else { return XCTFail("the card gave no contact") }
            let chat = caller.createChatByContactId(contactId: contact)
            // with the guide in the chat it has three tabs, and the row reaches the screen's right edge
            let app = caller.newMessage(viewType: 80) // DC_MSG_WEBXDC
            app.setFile(filepath: guide.path, fileName: "guide.xdc")
            caller.sendMessage(chatId: chat, message: app)
            let words = caller.newMessage(viewType: 10) // DC_MSG_TEXT
            words.text = "Hello"
            caller.sendMessage(chatId: chat, message: words)
        }
        try? FileManager.default.removeItem(at: card)

        let wave = dc.buttons["soundwave"], hangup = dc.buttons["call-hangup"]
        /// The system asks over the app: for notifications, and before a first call for the microphone. No to each.
        func answerTheSystem() {
            let no = springboard.alerts.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Don")).firstMatch
            if no.exists {
                no.tap()
            }
        }
        /// Whether a call starts within `seconds`: the call's screen comes, or the system's question before a first call.
        func rings(within seconds: TimeInterval) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if hangup.exists { return true }
                if springboard.alerts.firstMatch.exists {
                    answerTheSystem()
                    return hangup.waitForExistence(timeout: 8)
                }
                usleep(250_000)
            }
            return false
        }
        func endTheCall() {
            // the app's own word about a refused microphone lies over the call's buttons
            if dc.alerts.firstMatch.waitForExistence(timeout: 2) {
                dc.alerts.buttons[.localized("ok")].tap()
            }
            hangup.tap()
            XCTAssert(hangup.waitForNonExistence(timeout: 5), "the call's screen goes")
        }
        func place(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            dc.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        }

        dc.launch()
        XCTAssert(dc.staticTexts["Wavecallee"].firstMatch.waitForExistence(timeout: 10))
        answerTheSystem()
        dc.staticTexts["Wavecallee"].firstMatch.tap()
        let box = dc.textViews[.localized("write_message_desktop")]
        XCTAssert(box.waitForExistence(timeout: 10))
        answerTheSystem()
        XCTAssert(wave.waitForExistence(timeout: 5), "an empty message box has the soundwave")
        let microphone = dc.buttons[.localized("voice_message")]
        XCTAssert(microphone.exists && wave.frame.minX >= microphone.frame.maxX, "right of the microphone")
        let send = dc.buttons[.localized("menu_send")], keys = dc.keyboards.firstMatch
        let recorder = dc.navigationBars.buttons[.localized("menu_send")] // the recorder's own Send, at its top
        let gold = wave.frame, field = box.frame, talk = microphone.frame
        /// Two frames within a point of each other, side to side: the keyboard moves the box up and down.
        func aligned(_ one: CGRect, _ other: CGRect) -> Bool { abs(one.minX - other.minX) < 1 && abs(one.maxX - other.maxX) < 1 }
        /// The box as it must be with something to send: Send where the microphone was, the soundwave grey beside it.
        func greyBeside(_ when: String) {
            XCTAssert(send.waitForExistence(timeout: 3), when)
            XCTAssert(wave.exists && !wave.isEnabled && aligned(wave.frame, gold), "\(when): the soundwave is grey in its place: \(wave.frame), \(gold)")
            XCTAssert(abs(send.frame.midX - talk.midX) < 1, "\(when): Send is where the microphone was: \(send.frame), \(talk)")
            XCTAssert(aligned(box.frame, field), "\(when): the field has its width: \(box.frame), \(field)")
        }
        /// The box as it must be with nothing to send.
        func goldBeside(_ when: String) {
            XCTAssert(microphone.waitForExistence(timeout: 3) && send.waitForNonExistence(timeout: 3), "\(when): the microphone")
            XCTAssert(wave.exists && wave.isEnabled && aligned(wave.frame, gold), "\(when): the soundwave is gold in its place: \(wave.frame), \(gold)")
        }

        // 1. a fast double tap on Artifacts from Chat: that tab has no box, so no soundwave
        let artifacts = dc.buttons["tab-artifacts"]
        XCTAssert(artifacts.exists && dc.buttons["tab-guide"].exists, "a chat that holds the guide has three tabs")
        artifacts.doubleTap()
        XCTAssertFalse(rings(within: 3), "a fast double tap on Artifacts from Chat rings nobody")
        XCTAssert(artifacts.isSelected && !wave.exists, "the first tap went to Artifacts, where there is no soundwave")
        dc.buttons["tab-chat"].tap()
        XCTAssert(wave.waitForExistence(timeout: 3))

        // 2. the keyboard up, the box empty: gold. One letter: grey, and neither a tap nor a long press does a thing
        box.tap()
        XCTAssert(keys.waitForExistence(timeout: 5))
        goldBeside("keyboard up")
        dc.typeText("H")
        greyBeside("one letter")
        place(wave.frame.midX, wave.frame.midY).tap()
        place(wave.frame.midX, wave.frame.midY).press(forDuration: 1.5)
        XCTAssertFalse(dc.buttons[.localized("start_audio_call")].exists, "a long press on the grey one offers nothing")
        XCTAssertFalse(rings(within: 2), "nor does a tap on it ring")
        dc.typeText(XCUIKeyboardKey.delete.rawValue)
        goldBeside("the letter deleted")

        // 3. a fast double tap on Send, the keyboard up and then down: one message, no call, no recorder
        for (words, keyboardUp) in [("Once with keys", true), ("Once without", false)] {
            if !keys.exists {
                box.tap()
                XCTAssert(keys.waitForExistence(timeout: 5))
            }
            dc.typeText(words)
            if !keyboardUp {
                dc.tables.firstMatch.swipeDown()
                XCTAssert(keys.waitForNonExistence(timeout: 5))
            }
            greyBeside(words)
            place(send.frame.midX, send.frame.midY).doubleTap()
            XCTAssertFalse(rings(within: 3), "\(words): a fast double tap on Send rings nobody")
            XCTAssertFalse(recorder.exists, "\(words): nor does it open the recorder")
            goldBeside("\(words): sent")
            XCTAssertEqual(keys.exists, keyboardUp, "\(words): the keyboard stays as it was")
            XCTAssertEqual(dc.tables.firstMatch.cells.containing(NSPredicate(format: "label CONTAINS %@", words)).count, 1, "\(words): one message")
        }

        // 4. the known-bad rows. The gold one rings, with the keyboard up too, and the keyboard goes as the call comes
        box.tap()
        XCTAssert(keys.waitForExistence(timeout: 5))
        sleep(2) // longer than the dead second
        wave.tap()
        XCTAssert(rings(within: 8), "known-bad row: the gold soundwave, tapped for itself, rings")
        endTheCall()
        XCTAssertFalse(keys.exists, "the keyboard went as the call came")
        sleep(2)
        microphone.tap()
        XCTAssert(recorder.waitForExistence(timeout: 5), "known-bad row: the microphone, tapped for itself, opens the recorder")
    }

    @MainActor func testCompose() throws {
        let (contact, qr) = DcAccounts.shared.opened { dcAccounts in
            let contact = dcAccounts.selectConfiguredProfile(online: true)
            dcAccounts.selectConfiguredProfile(online: true)
            return (contact, contact.getSecurejoinQr(chatId: 0).flatMap(URL.init(string:)))
        }
        guard let qr else { return XCTFail("Failed to get secure join qr") }

        dc.open(qr)
        dc.buttons[.localized("ok")].tap()
        XCTAssert(dc.staticTexts[.localized("chat_protection_enabled_tap_to_learn_more")].waitForExistence(timeout: 3))
        XCTAssert(dc.textViews[.localized("write_message_desktop")].waitForExistence(timeout: 10))
        dc.textViews[.localized("write_message_desktop")].tap()
        dc.typeText("Hi")
        dc.buttons[.localized("menu_send")].tap()
        dc.backButton.tap()

        // Create group
        dc.buttons[.localized("menu_new_chat")].tap()
        dc.staticTexts[.localized("menu_new_group")].tap()
        dc.staticTexts[.localized("group_name") + ":"].tap()
        dc.typeText("Test Group")
        dc.staticTexts[.localized("chat_description")].tap()
        dc.typeText("Test Description")
        dc.staticTexts[.localized("group_add_members")].tap()
        dc.staticTexts[contact.displayname!].tap()
        dc.buttons["Done"].tap()
        dc.buttons[.localized("create")].tap()
        XCTAssert(dc.textViews[.localized("write_message_desktop")].waitForExistence(timeout: 3))
        dc.textViews[.localized("write_message_desktop")].tap()
        dc.typeText("Hi")
        dc.buttons[.localized("menu_send")].tap()
        // Check if compose vc is removed
        dc.backButton.tap()
        XCTAssert(dc.navigationBars[.localized("pref_chats")].waitForExistence(timeout: 1))
        // Check if group description was added
        dc.staticTexts["Test Group"].tap()
        dc.navigationBars.staticTexts["Test Group"].tap()
        XCTAssert(dc.buttons["Test Description"].exists)
        dc.backButton.tap()
        dc.backButton.tap()

        // Create Channel
        dc.buttons[.localized("menu_new_chat")].tap()
        dc.staticTexts[.localized("new_channel")].tap()
        dc.staticTexts[.localized("channel_name") + ":"].tap()
        dc.typeText("Test Channel")
        dc.staticTexts[.localized("chat_description")].tap()
        dc.typeText("Test Description")
        dc.buttons[.localized("create")].tap()
        XCTAssert(dc.textViews[.localized("write_message_desktop")].waitForExistence(timeout: 3))
        dc.textViews[.localized("write_message_desktop")].tap()
        dc.typeText("Hi")
        dc.buttons[.localized("menu_send")].tap()
        // Check if compose vc is removed
        dc.backButton.tap()
        XCTAssert(dc.navigationBars[.localized("pref_chats")].waitForExistence(timeout: 1))
        // Check if group description was added
        dc.staticTexts["Test Channel"].tap()
        dc.navigationBars.staticTexts["Test Channel"].tap()
        XCTAssert(dc.buttons["Test Description"].exists)
        dc.backButton.tap()
        dc.backButton.tap()
    }
}

// swiftlint:enable superfluous_disable_command line_length


extension DcAccounts {
    @discardableResult
    func opened<T>(_ batch: (DcAccounts) -> T) -> T {
        dc.terminate()
        openDatabase(writeable: true)
        defer { closeDatabase() }
        return batch(self)
    }

    /// Find the accounts database that the simulator is using
    static func simulatorDBLocation() -> URL? {
        try? FileManager.default.contentsOfDirectory(
            at: sharedResources.appending(path: "Containers/Shared/AppGroup"),
            includingPropertiesForKeys: [.isDirectoryKey]
        )
        .filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
        .first { FileManager.default.fileExists(atPath: $0.appending(path: "accounts").path) }
    }

    @discardableResult
    func selectUnconfiguredProfile() -> DcContext {
        let unconfigured = getAll().map(get(id:)).first(where: { !$0.isConfigured() }) ?? get(id: add())
        unconfigured.setConfig("test_relay_set", transport.absoluteString)
        unconfigured.setConfigBool("ui.ios.test_profile", true)
        XCTAssert(select(id: unconfigured.id))
        return unconfigured
    }

    @discardableResult
    func selectConfiguredProfile(online: Bool, caller: String = #function, line: Int = #line) -> DcContext {
        let newProfile = selectUnconfiguredProfile()
        let name = caller + ":\(line)"
        if online {
            XCTAssert(true == (try? newProfile.initTransports(qrCode: nil)))
            blockingCall(method: "wait_for_all_work_done", newProfile.id)
        } else {
            newProfile.addPseudoTransport(addr: "ios.test.\(name)@delta.chat")
            newProfile.setConfig("configured_addr", "ci-ios.test.\(name)@delta.chat")
            newProfile.setConfigBool("bcc_self", false)
        }
        newProfile.setConfig("displayname", "\(name)")
        return newProfile
    }

    func removeTestProfiles() {
        let profiles = getAll().compactMap(get(id:))
        for context in profiles where context.getConfigBool("ui.ios.test_profile") {
            _ = remove(id: context.id)
        }
    }
}

extension DcContext {
    public func addPseudoTransport(addr: String) {
        dc_add_pseudo_transport(contextPointer, addr)
    }
}

extension XCUIElementTypeQueryProvider {
    var backButton: XCUIElement {
        buttons["BackButton"]
    }
}

extension XCUIElementQuery {
    subscript(containing text: String) -> XCUIElement {
        matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}
