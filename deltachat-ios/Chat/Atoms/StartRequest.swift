import Foundation

/// What a `start` atom asks for, read from its signed body: `key: value` lines, each known, each once.
/// The headline is made here from those lines. The asker's own title could say something else.
struct StartRequest {
    let lines: [(key: String, value: String)]
    let headline: String
    let expires: Date

    private static let known: Set<String> = ["do", "seat", "address", "host", "account", "model", "folder", "key", "expires", "nonce"]

    init?(body: String) {
        var lines: [(key: String, value: String)] = []
        for line in body.components(separatedBy: "\n") {
            guard let colon = line.range(of: ": ") else { return nil }
            let key = String(line[..<colon.lowerBound]), value = String(line[colon.upperBound...])
            guard Self.known.contains(key), !lines.contains(where: { $0.key == key }),
                  !value.isEmpty, value == value.trimmingCharacters(in: .whitespaces) else { return nil }
            lines.append((key, value))
        }
        // the headline is made of these two, so they are names and never a sentence
        func isName(_ text: String) -> Bool { text.count <= 32 && text.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") } }
        func value(_ key: String) -> String? { lines.first { $0.key == key }?.value }
        guard value("do") == "start-agent", let seat = value("seat"), let host = value("host"), isName(seat), isName(host),
              let expires = value("expires").flatMap({ ISO8601DateFormatter().date(from: $0) }) else { return nil }
        self.lines = lines
        self.headline = "Start \(seat.prefix(1).uppercased() + seat.dropFirst()) on \(host)"
        self.expires = expires
    }

    var hasExpired: Bool { expires <= Date() }

    /// In the phone's own time zone and style.
    var expiresText: String {
        let format = DateFormatter()
        let thisYear = Calendar.current.isDate(expires, equalTo: Date(), toGranularity: .year)
        format.setLocalizedDateFormatFromTemplate(Calendar.current.isDateInToday(expires) ? "jmm" : thisYear ? "EEEEdMMMMjmm" : "EEEEdMMMMyyyyjmm")
        return format.string(from: expires)
    }
}
