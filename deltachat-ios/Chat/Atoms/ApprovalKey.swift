import CryptoKit
import DcCore
import Foundation
import LocalAuthentication

/// This phone's approval key. It lives in the Secure Enclave and signs only for its owner's face.
///
/// Never `Utils.authenticateDeviceOwner`: that opens a lock, takes the passcode too, and calls back
/// as a yes when the phone can't ask.
enum ApprovalKey {
    static let namespace = "atom-approval@voicemode.dev"
    private static let store = "approval_enclave_key"
    private static let facesStore = "approval_key_faces"

    enum Failure: LocalizedError {
        case cannotAsk
        case notSigned
        /// The enclave ends the key when Face ID is set up again, and a restored phone can't use the old one.
        case keyEnded

        var errorDescription: String? {
            switch self {
            case .cannotAsk: "Not signed. Face ID isn't set up or can't be used now."
            case .notSigned: "Not signed. You can try again."
            case .keyEnded: "Not signed. Face ID was set up again, or this phone was restored, so its approval key has ended. It needs a new one."
            }
        }
    }

    /// Asks for a face, then signs. Every road out but the last line is an error.
    static func sign(_ text: Data, reason: String) async throws -> String {
        let context = LAContext()
        context.localizedFallbackTitle = "" // no passcode road
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { throw Failure.cannotAsk }
        let faces = context.evaluatedPolicyDomainState // changes when Face ID is set up again
        let blob = try stored() ?? create()
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) else { throw Failure.notSigned }
        guard let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context) else { throw Failure.keyEnded }
        guard let signature = try? key.signature(for: SSHSignature.toSign(text, namespace: namespace)) else {
            // only a changed face ends the key; anything else may pass, so nobody is told to throw it away
            throw faces != UserDefaults.standard.data(forKey: facesStore) ? Failure.keyEnded : Failure.notSigned
        }
        guard key.publicKey.isValidSignature(signature, for: SSHSignature.toSign(text, namespace: namespace)) else { throw Failure.notSigned }
        return SSHSignature.armored(signature, key: key.publicKey, namespace: namespace)
    }

    /// The public half, as one OpenSSH line. Makes the key if there is none yet; asks for nothing.
    static func publicLine() throws -> String {
        "ecdsa-sha2-nistp256 " + SSHSignature.publicKey(try publicKey()).base64EncodedString()
    }

    /// As `ssh-keygen -l` prints it.
    static func fingerprint() throws -> String {
        "SHA256:" + Data(SHA256.hash(data: SSHSignature.publicKey(try publicKey()))).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    private static func publicKey() throws -> P256.Signing.PublicKey {
        try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: try stored() ?? create()).publicKey
    }

    /// Throws the old key away. The new one counts only once it is on the owner's list.
    static func startAgain() { UserDefaults.standard.removeObject(forKey: store) }

    /// There is a key, and this phone can't open it: a restored phone, say. Only a new one helps.
    static var isUnusable: Bool { stored() != nil && (try? publicKey()) == nil }

    private static func stored() -> Data? { UserDefaults.standard.data(forKey: store) }

    /// The blob is wrapped by this phone's enclave: it is of no use on any other device.
    private static func create() throws -> Data {
        #if targetEnvironment(simulator)
        let flags: SecAccessControlCreateFlags = [.privateKeyUsage] // a simulator has no biometry key; Face ID is still asked above
        #else
        let flags: SecAccessControlCreateFlags = [.privateKeyUsage, .biometryCurrentSet]
        #endif
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, nil) else { throw Failure.cannotAsk }
        let blob = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access).dataRepresentation
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { throw Failure.cannotAsk }
        UserDefaults.standard.set(context.evaluatedPolicyDomainState, forKey: facesStore)
        UserDefaults.standard.set(blob, forKey: store)
        return blob
    }
}

/// How far this phone's key has come in one chat. It decides what the screen offers and nothing else:
/// whether an approval counts is for the check on the other side, by the list its owner signed.
enum KeyInChat {
    case notSent, waiting, counts

    /// What the bot puts on the key's message once the key is on the list.
    static let tick = "\u{2705}"
    private static let store = "approval_key_sent"

    init(chat: DcChat, _ dcContext: DcContext) {
        // no record: said without opening, or making, a key
        guard let id = Self.sent[Self.place(chat.id, dcContext)], let line = try? ApprovalKey.publicLine() else { self = .notSent; return }
        let message = dcContext.getMessage(id: id)
        let isThere = message.chatId == chat.id && message.isFromCurrentSender && message.state != DC_STATE_OUT_FAILED
        let members = chat.getContactIds(dcContext)
        self.init(line: line, sentText: isThere ? message.text : nil, other: members.count == 1 ? members[0] : nil,
                  reactions: dcContext.getMessageReactions(messageId: id)?.reactionsByContact ?? [:])
    }

    /// `sentText` is what the key's message says, if it is still there. A new key makes a new line, so it must be sent again.
    init(line: String, sentText: String?, other: Int?, reactions: [Int: [String]]) {
        guard sentText == line else { self = .notSent; return }
        self = other.flatMap { reactions[$0] }?.contains(Self.tick) == true ? .counts : .waiting
    }

    static func noteSent(messageId: Int, chatId: Int, _ dcContext: DcContext) {
        var all = sent
        all[place(chatId, dcContext)] = messageId
        UserDefaults.standard.set(all, forKey: store)
    }

    private static var sent: [String: Int] { UserDefaults.standard.dictionary(forKey: store) as? [String: Int] ?? [:] }
    private static func place(_ chatId: Int, _ dcContext: DcContext) -> String { "\(dcContext.id)/\(chatId)" }
}
