import CryptoKit
import DcCore
import Foundation
import LocalAuthentication
import Testing
import UIKit
@testable import deltachat_ios

/// The phone makes no key without Face ID, and a fresh simulator has none set up.
private let hasFaceID = ConditionTrait.enabled("Set up Face ID in this simulator: Features, Face ID, Enrolled") {
    LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
}

/// The screen that gives this phone's approval key away, once: the line it sends is the key it names.
@Suite(.serialized)
@MainActor
struct ApprovalKeyTests {
    private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + all(type, in: $0) }
    }

    @Test(hasFaceID) func theLineIsAnOpenSSHKeyAndStaysTheSame() throws {
        let line = try ApprovalKey.publicLine()
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        #expect(parts.count == 2 && parts[0] == "ecdsa-sha2-nistp256")
        let blob = try #require(Data(base64Encoded: String(parts[1])))
        #expect(blob.count == 104) // type, curve name and a 65-byte point, each with its length
        #expect(blob[4..<23] == Data("ecdsa-sha2-nistp256".utf8) && blob[39] == 4)
        #expect(try ApprovalKey.publicLine() == line)
        let hash = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        #expect(try ApprovalKey.fingerprint() == "SHA256:" + hash)
    }

    @Test(hasFaceID) func sendGivesTheLineOnceAndOnlyWhenPressed() throws {
        var sent: [String] = []
        let screen = ApprovalKeyViewController { sent.append($0) }
        screen.loadViewIfNeeded()
        let shown = all(UILabel.self, in: screen.view).compactMap(\.text)
        #expect(shown.contains(try ApprovalKey.fingerprint()))
        #expect(sent.isEmpty)
        let send = try #require(all(UIButton.self, in: screen.view).first { $0.configuration?.title == "Send to this chat" })
        #expect(!send.isHidden)
        send.sendActions(for: .primaryActionTriggered)
        #expect(sent == [try ApprovalKey.publicLine()])
    }

    @Test(hasFaceID) func aKeyThatOpensTheSecondTimeIsKept() throws {
        let line = try ApprovalKey.publicLine()
        var reads: [ApprovalKeyViewController.Reading] = [.unusable, .key(line: line, fingerprint: "print")]
        var sent: [String] = []
        let screen = ApprovalKeyViewController(read: { reads.removeFirst() }, onSend: { sent.append($0) })
        screen.loadViewIfNeeded()
        #expect(button("Make and send a new key", in: screen) == nil)
        try #require(button("Try again", in: screen)).sendActions(for: .primaryActionTriggered)
        #expect(sent.isEmpty)
        #expect(try ApprovalKey.publicLine() == line)
        try #require(button("Send to this chat", in: screen)).sendActions(for: .primaryActionTriggered)
        #expect(sent == [line])
    }

    @Test(hasFaceID) func aNewKeyIsMadeOnlyAfterASecondFailure() throws {
        let line = try ApprovalKey.publicLine()
        var fails = 2
        var sent: [String] = []
        let screen = ApprovalKeyViewController(read: { fails -= 1; return fails >= 0 ? .unusable : .now() }, onSend: { sent.append($0) })
        screen.loadViewIfNeeded()
        try #require(button("Try again", in: screen)).sendActions(for: .primaryActionTriggered)
        #expect(try ApprovalKey.publicLine() == line)
        try #require(button("Make and send a new key", in: screen)).sendActions(for: .primaryActionTriggered)
        #expect(sent == [try ApprovalKey.publicLine()] && sent != [line])
    }

    /// The checker takes a signature by the use it names, so a change here is a change there first.
    @Test func anApprovalNamesItsUse() throws {
        #expect(ApprovalKey.namespace == "atom-approval@voicemode.dev")
        let key = P256.Signing.PrivateKey()
        let text = Data("words".utf8)
        let signature = try key.signature(for: SSHSignature.toSign(text, namespace: ApprovalKey.namespace))
        let armored = SSHSignature.armored(signature, key: key.publicKey, namespace: ApprovalKey.namespace)
        let blob = try #require(Data(base64Encoded: armored.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()))
        #expect(blob.range(of: SSHSignature.string("atom-approval@voicemode.dev")) != nil)
    }

    // MARK: - what the card may offer

    private let tick = [7: ["\u{2705}"]]

    @Test func aKeyThisChatHasNotHadMustBeSent() {
        #expect(KeyInChat(line: "key", sentText: nil, other: 7, reactions: tick) == .notSent)
        #expect(KeyInChat(line: "new key", sentText: "key", other: 7, reactions: tick) == .notSent)
    }

    @Test func onlyTheOtherMembersTickCounts() {
        #expect(KeyInChat(line: "key", sentText: "key", other: 7, reactions: tick) == .counts)
        #expect(KeyInChat(line: "key", sentText: "key", other: 7, reactions: [:]) == .waiting)
        #expect(KeyInChat(line: "key", sentText: "key", other: 7, reactions: [1: ["\u{2705}"]]) == .waiting)
        #expect(KeyInChat(line: "key", sentText: "key", other: 7, reactions: [7: ["\u{1F44D}"]]) == .waiting)
        #expect(KeyInChat(line: "key", sentText: "key", other: nil, reactions: tick) == .waiting)
    }

    /// A small signed atom, by a key made here.
    static func signedMail(type: String = "start", _ words: String = "words") throws -> Data {
        let asker = Curve25519.Signing.PrivateKey(), ns = "test"
        let values = [("type", type), ("from", "ada@test"), ("subject", "Start"), ("message-id", "<1@test>"), ("date", "today"), ("content-type", "text/plain; charset=utf-8")]
        let digest = Data(SHA256.hash(data: Data("content-type: text/plain; charset=utf-8\n\n\(words)\n".utf8))).base64EncodedString()
        let tags = "v=2; a=sshsig; n=\(ns); h=\(values.map(\.0).joined(separator: ":")); p=\(digest)"
        let headers = values.map { "\($0.0): \($0.1)\n" }.joined()
        let key = SSHSignature.string("ssh-ed25519") + SSHSignature.string(asker.publicKey.rawRepresentation)
        let signature = try asker.signature(for: SSHSignature.toSign(Data("x-session-signature: \(tags)\n\(headers)".utf8), namespace: ns))
        let blob = Data("SSHSIG".utf8) + SSHSignature.number(1) + SSHSignature.string(key) + SSHSignature.string(ns) + SSHSignature.string("")
            + SSHSignature.string("sha512") + SSHSignature.string(SSHSignature.string("ssh-ed25519") + SSHSignature.string(signature))
        return Data("\(headers)x-session-signature: \(tags); b=\(blob.base64EncodedString())\n\n\(words)\n".utf8)
    }

    private func sheet(_ key: @escaping () -> KeyInChat, standing: ApproveViewController.Standing = .open, again: Bool = false,
                       sent: @escaping (String) -> Void = { _ in }) throws -> ApproveViewController {
        let start = try #require(StartRequest(body: "do: start-agent\nseat: ada\nhost: studio\nexpires: 2099-01-01T00:00:00Z"))
        let atom = try AtomMail(raw: Self.signedMail())
        let sheet = ApproveViewController(atom: atom, sender: "Ada", start: start, standing: standing, maySignAgain: again, keyInChat: key,
                                          onAnswer: { _ in Issue.record("nothing may be answered here"); return false },
                                          onSendKey: { sent($0); return true })
        sheet.loadViewIfNeeded()
        return sheet
    }

    private func button(_ title: String, in sheet: UIViewController) -> UIButton? {
        all(UIButton.self, in: sheet.view).first { $0.configuration?.title == title && !$0.isHidden }
    }

    @Test(hasFaceID) func theFirstTapSendsTheKeyAndTheTickOpensTheSheet() throws {
        var key = KeyInChat.notSent
        var sent: [String] = []
        let sheet = try sheet({ key }, sent: { sent.append($0); key = .waiting })
        #expect(button("Approve with Face ID", in: sheet) == nil)
        try #require(button("Send this phone's key", in: sheet)).sendActions(for: .primaryActionTriggered)
        #expect(sent == [try ApprovalKey.publicLine()])

        #expect(try #require(button("Waiting for your list", in: sheet)).isEnabled == false)
        #expect(all(UILabel.self, in: sheet.view).contains { !$0.isHidden && $0.text?.contains((try? ApprovalKey.fingerprint()) ?? "none") == true })
        try #require(button("Send the key again", in: sheet)).sendActions(for: .primaryActionTriggered)
        #expect(sent.count == 2)

        key = .counts
        NotificationCenter.default.post(name: Event.messageReadDeliveredFailedReaction, object: nil)
        #expect(button("Approve with Face ID", in: sheet) != nil)
        #expect(button("Send the key again", in: sheet) == nil)
    }

    @Test func onlyWhatCouldStillCountIsSignedAgain() throws {
        #expect(button("Sign again", in: try sheet({ .counts }, standing: .approved, again: true)) != nil)
        for standing in [ApproveViewController.Standing.approved, .tooLate, .wrongChat] {
            let closed = try sheet({ .notSent }, standing: standing)
            #expect(button("Sign again", in: closed) == nil && button("Send this phone's key", in: closed) == nil)
        }
    }
}
