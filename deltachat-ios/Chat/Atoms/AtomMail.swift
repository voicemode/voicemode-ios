import CryptoKit
import Foundation

/// An atom: one signed mail, read from the file a chat message carries.
///
/// Reads only the plain form our mail kit writes and refuses the rest, so that what is shown is
/// what was signed. The signed text is sessionmail's `canonical()` (`_sig.py`): the headers named
/// in `h=`, and a digest of each body part.
struct AtomMail {
    enum Refusal: Error, Equatable {
        case notAnAtom
        case unreadable(String)
        case badSignature
    }

    let type: String
    let title: String
    let from: String
    let messageId: String
    let body: String
    /// The words the asker signed. An approval is a second signature on these same bytes.
    let signedText: Data
    /// The asker's ed25519 key. The mail names it itself, so it proves "unchanged", not "who".
    let signerKey: Data

    /// These exact words, by their hash. A mail's id can be copied; this can't.
    var fingerprint: String { Data(SHA256.hash(data: signedText)).base64EncodedString() }

    static let maxBytes = 64 * 1024

    init(raw: Data) throws {
        guard raw.count <= Self.maxBytes else { throw Refusal.notAnAtom }
        let text = Data(raw.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            .map { $0.last == 13 ? $0.dropLast() : $0 }.joined(separator: [10]))
        guard let end = text.range(of: Data("\n\n".utf8)) else { throw Refusal.notAnAtom }
        let fields = Self.fields(text[..<end.lowerBound])
        guard fields.contains(where: { $0.name == "type" }), fields.contains(where: { $0.name == "x-session-signature" }) else { throw Refusal.notAnAtom }

        func one(_ name: String) throws -> String {
            let found = fields.filter { $0.name == name }
            guard found.count == 1, let value = String(data: Self.collapse(found[0].value), encoding: .utf8) else {
                throw Refusal.unreadable("\(name) is not there once")
            }
            return value
        }

        let tags = try Self.tags(try one("x-session-signature"))
        guard tags["v"] == "2", tags["a"] == "sshsig", let ns = tags["n"], let h = tags["h"], let p = tags["p"],
              let blob = tags["b"].flatMap({ Data(base64Encoded: $0) }) else { throw Refusal.unreadable("signature header") }
        let names = h.components(separatedBy: ":")
        guard Set(names).count == names.count else { throw Refusal.unreadable("h= names a header twice") }
        for name in ["type", "from", "subject", "message-id", "date", "content-type"] where !names.contains(name) {
            throw Refusal.unreadable("\(name) is not signed")
        }
        // a header that is there twice reads one way here and another way elsewhere
        for name in names where fields.filter({ $0.name == name }).count > 1 { throw Refusal.unreadable("\(name) is there twice") }

        // one plain text part, sent as it is; anything else is a file, not a card
        guard try one("content-type").lowercased() == "text/plain; charset=utf-8",
              !fields.contains(where: { $0.name == "content-disposition" }) else { throw Refusal.unreadable("not one plain text part") }
        let encodings = fields.filter { $0.name == "content-transfer-encoding" }
        guard encodings.count <= 1, encodings.allSatisfy({ ["7bit", "8bit"].contains(String(data: Self.collapse($0.value), encoding: .utf8)?.lowercased()) }) else {
            throw Refusal.unreadable("content-transfer-encoding")
        }
        var words = Data(text[end.upperBound...])
        while words.last == 10 { words.removeLast() }
        guard let body = String(data: words, encoding: .utf8) else { throw Refusal.unreadable("body is not UTF-8") }
        let part = Data("content-type: text/plain; charset=utf-8\n\n".utf8) + words + Data("\n".utf8)
        guard Data(SHA256.hash(data: part)).base64EncodedString() == p else { throw Refusal.badSignature }

        var signed = Data("x-session-signature: v=2; a=sshsig; n=\(ns); h=\(h); p=\(p)\n".utf8)
        for name in names {
            signed += Data("\(name): ".utf8) + Self.collapse(fields.first { $0.name == name }?.value ?? Data()) + Data("\n".utf8)
        }

        do {
            self.signerKey = try SSHSignature.verifyEd25519(blob: blob, message: signed, namespace: ns)
        } catch {
            // our kit signs a bare name with its machine's name filled in, which this phone can't know: nobody changed it
            for name in names where ["from", "to", "cc"].contains(name) {
                let value = String(data: Self.collapse(fields.first { $0.name == name }?.value ?? Data()), encoding: .utf8) ?? ""
                if !value.isEmpty, value.components(separatedBy: ",").contains(where: { !$0.contains("@") }) { throw Refusal.unreadable("\(name) is not a full address") }
            }
            throw error
        }
        self.signedText = signed
        self.type = try one("type")
        self.title = try one("subject")
        self.from = try one("from")
        self.messageId = try one("message-id")
        self.body = body
        for shown in [title, from, messageId, body] {
            if let bad = Self.hiddenCharacter(in: shown) { throw Refusal.unreadable("hidden character \(bad)") }
        }
        // a start is read by a program: a letter from another alphabet can look like one of ours
        if type == "start", !(title + body).allSatisfy(\.isASCII) { throw Refusal.unreadable("a letter that is not plain ASCII") }
    }

    /// A reply that carries the person's signature. The proof is the signature: whoever sends this proves nothing by it.
    static func approval(of request: AtomMail, headline: String, signature: String, date: Date) -> Data {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        // the base64 alone, folded; the checker puts the BEGIN and END lines back
        let folded = signature.components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix("-----") }.joined(separator: "\n ")
        return Data("""
        Type: approval
        Subject: Approved: \(headline)
        Date: \(stamp.string(from: date))
        In-Reply-To: \(request.messageId)
        Signs: \(request.messageId)
        Signature: \(folded)
        MIME-Version: 1.0
        Content-Type: text/plain; charset=utf-8

        Approved with Face ID: \(headline)

        """.utf8)
    }

    /// The title of an approval this phone wrote. Only for showing this phone's own outgoing message.
    static func approvalTitle(raw: Data) -> String? {
        guard raw.count <= maxBytes, let text = String(data: raw, encoding: .utf8), text.hasPrefix("Type: approval\nSubject: ") else { return nil }
        return text.components(separatedBy: "\n")[1].replacingOccurrences(of: "Subject: ", with: "")
    }

    // MARK: - reading

    private static func fields(_ head: Data) -> [(name: String, value: Data)] {
        var out: [(name: String, value: Data)] = []
        var open = false
        for line in head.split(separator: 10, omittingEmptySubsequences: false) {
            if line.first == 32 || line.first == 9 {
                if open { out[out.count - 1].value += Data([10]) + line }
                continue
            }
            open = false
            guard let colon = line.firstIndex(of: UInt8(ascii: ":")),
                  let name = String(data: Data(line[..<colon]), encoding: .ascii)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            out.append((name.lowercased(), Data(line[line.index(after: colon)...])))
            open = true
        }
        return out
    }

    private static func collapse(_ value: Data) -> Data {
        Data(value.split { [9, 10, 11, 12, 13, 32].contains($0) }.joined(separator: [32]))
    }

    private static func tags(_ value: String) throws -> [String: String] {
        var out: [String: String] = [:]
        for piece in value.components(separatedBy: ";") where !piece.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let eq = piece.firstIndex(of: "=") else { throw Refusal.unreadable("signature header") }
            let tag = piece[..<eq].trimmingCharacters(in: .whitespaces)
            guard out[tag] == nil else { throw Refusal.unreadable("signature tag twice") }
            out[tag] = piece[piece.index(after: eq)...].filter { $0 != " " }
        }
        return out
    }

    /// Characters that hide, reorder or fake what is read.
    static func hiddenCharacter(in text: String) -> String? {
        for scalar in text.unicodeScalars where scalar != "\n" {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
                return "U+" + String(scalar.value, radix: 16, uppercase: true)
            default: continue
            }
        }
        return nil
    }
}

/// OpenSSH's signature format (PROTOCOL.sshsig), so `ssh-keygen -Y verify` checks what we make.
enum SSHSignature {
    static func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
    static func string(_ data: Data) -> Data { number(data.count) + data }
    static func string(_ text: String) -> Data { string(Data(text.utf8)) }

    static func toSign(_ message: Data, namespace: String) -> Data {
        Data("SSHSIG".utf8) + string(namespace) + string("") + string("sha512") + string(Data(SHA512.hash(data: message)))
    }

    static func publicKey(_ key: P256.Signing.PublicKey) -> Data {
        string("ecdsa-sha2-nistp256") + string("nistp256") + string(key.x963Representation)
    }

    static func armored(_ signature: P256.Signing.ECDSASignature, key: P256.Signing.PublicKey, namespace: String) -> String {
        func mpint(_ number: Data) -> Data {
            let bytes = Data(number.drop { $0 == 0 })
            return string((bytes.first ?? 0) > 0x7F ? Data([0]) + bytes : bytes)
        }
        let raw = signature.rawRepresentation
        let blob = Data("SSHSIG".utf8) + number(1)
            + string(publicKey(key)) + string(namespace) + string("") + string("sha512")
            + string(string("ecdsa-sha2-nistp256") + string(mpint(raw.prefix(32)) + mpint(raw.suffix(32))))
        let lines = blob.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN SSH SIGNATURE-----\n\(lines)\n-----END SSH SIGNATURE-----\n"
    }

    /// Checks an ed25519 signature and returns the key that made it.
    static func verifyEd25519(blob: Data, message: Data, namespace: String) throws -> Data {
        var rest = Data(blob)
        func take(_ count: Int) throws -> Data {
            guard rest.count >= count else { throw AtomMail.Refusal.badSignature }
            defer { rest = Data(rest.dropFirst(count)) }
            return Data(rest.prefix(count))
        }
        func next() throws -> Data { try take(try take(4).reduce(0) { $0 << 8 | Int($1) }) }
        guard try take(6) == Data("SSHSIG".utf8), try take(4) == Data([0, 0, 0, 1]) else { throw AtomMail.Refusal.badSignature }
        let key = try next(), ns = try next(), reserved = try next(), hash = try next(), sig = try next()
        guard rest.isEmpty, ns == Data(namespace.utf8), reserved.isEmpty, hash == Data("sha512".utf8) else { throw AtomMail.Refusal.badSignature }
        rest = key
        guard try next() == Data("ssh-ed25519".utf8) else { throw AtomMail.Refusal.badSignature }
        let publicKey = try next()
        rest = sig
        guard try next() == Data("ssh-ed25519".utf8) else { throw AtomMail.Refusal.badSignature }
        let signature = try next()
        guard rest.isEmpty, let ed = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              ed.isValidSignature(signature, for: toSign(message, namespace: namespace)) else { throw AtomMail.Refusal.badSignature }
        return publicKey
    }
}
