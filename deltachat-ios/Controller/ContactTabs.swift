import Foundation

/// The row's order.
enum ContactTab: String, CaseIterable, Equatable {
    case chat, session, guide, artifacts

    /// Whether the chat's message box stands in this tab. In Session it is the
    /// chat's own, left standing: what is typed there goes to the agent as a message.
    var hasBox: Bool { self == .chat || self == .session }
}

/// Which tabs a chat gets.
enum ContactTabs {
    /// What is known about one chat. Everything is false until said otherwise.
    struct Facts: Equatable {
        var isMultiUser = false     // not one-to-one: a group, a channel, a mailing list
        var isSelfTalk = false      // Saved Messages
        var isDeviceTalk = false    // the device chat
        var isMailinglist = false
        var isChannel = false       // a broadcast, in or out
        var isContactRequest = false // a stranger's first message, until accepted
        var agent = false           // one-to-one: the contact is an agent; otherwise: some member is
        var hasGuide = false        // the chat holds the app's guide
        var hasSessionView = false  // the chat holds a Session View
        var guideBundled = false    // the app carries a guide
        var canSend = false
    }

    /// The tabs for `facts`, in the row's order. `current`, the tab in front,
    /// stays even when the facts no longer give it.
    static func tabs(_ facts: Facts, keeping current: ContactTab? = nil) -> [ContactTab] {
        ContactTab.allCases.filter { $0 == current || gives(facts, $0) }
    }

    private static func gives(_ facts: Facts, _ tab: ContactTab) -> Bool {
        // Saved Messages, the device chat, a mailing list and a channel are
        // neither a person nor a group. Nor is a request, yet: a stranger's
        // status can say anything, and must not earn a tab before being accepted.
        let neither = facts.isSelfTalk || facts.isDeviceTalk || facts.isMailinglist || facts.isChannel
            || facts.isContactRequest
        switch tab {
        case .chat, .artifacts:
            return true
        case .session:
            return !neither && !facts.isMultiUser && (facts.agent || facts.hasSessionView)
        case .guide:
            // A guide already there can be looked at; a new one needs a send.
            return !neither && facts.guideBundled && (facts.hasGuide || (facts.agent && facts.canSend))
        }
    }
}

/// What is new on the tabs not in front: a gold dot each. It is kept while the
/// contact is open and no longer: a contact opens on Chat, where whatever came
/// while away stands in the list.
struct TabNews: Equatable {
    private var waiting: Set<ContactTab> = []

    /// Another's message came while `current` was in front. `home` is the tab it
    /// lives in, when it is the guide or a Session View; `isArtifact` says it is
    /// something the Artifacts tab holds.
    mutating func came(home: ContactTab?, isArtifact: Bool, on current: ContactTab) {
        if let home {
            light(home, on: current)
        } else if isArtifact, current != .chat {
            // In front of Chat it came before the person's eyes: a dot would only leave them a chore.
            light(.artifacts, on: current)
        }
    }

    /// The app in `home` was updated. The guide moved, so the agent is showing something;
    /// a Session View is updated every few seconds while the agent works, and a
    /// dot for that would never go out.
    mutating func updated(home: ContactTab?, on current: ContactTab) {
        if home == .guide {
            light(.guide, on: current)
        }
    }

    /// The person opened this tab: the one thing that puts its dot out.
    mutating func opened(_ tab: ContactTab) {
        waiting.remove(tab)
    }

    /// The tabs with a dot. Chat's is the core's own count of unread messages:
    /// a message is read only while Chat is in front.
    func dots(on current: ContactTab, unread: Int) -> Set<ContactTab> {
        (unread > 0 ? waiting.union([.chat]) : waiting).subtracting([current])
    }

    private mutating func light(_ tab: ContactTab, on current: ContactTab) {
        if tab != current {
            waiting.insert(tab)
        }
    }
}

/// The line over the message box in the Session tab: what became of the message
/// sent from there. In Chat the bubble says it; in Session the words show
/// only when the agent takes them up, which may be minutes.
///
/// Every `now` is a clock that only goes forward, in seconds. The caller
/// passes it; nothing here reads a clock.
struct SentLine: Equatable {
    enum Shows: Equatable { case nothing, sending, sent, failed }

    /// How long "Sent to ..." stays.
    static let stays: TimeInterval = 3

    private(set) var shows: Shows = .nothing
    /// The message the line is about.
    private(set) var messageId: Int?
    private var since: TimeInterval = 0

    /// The person sent this message from the Session tab.
    mutating func sent(_ id: Int, at now: TimeInterval) {
        messageId = id
        shows = .sending
        since = now
    }

    /// The core's word on a message: it has left, or it could not. A word on any
    /// other message changes nothing; nor does "it has left" once it has failed.
    mutating func heard(_ id: Int, left: Bool, failed: Bool, at now: TimeInterval) {
        guard id == messageId else { return }
        if failed {
            shows = .failed
        } else if left, shows == .sending {
            shows = .sent
            since = now
        }
    }

    /// Time went by: "Sent to ..." goes after three seconds. The other two stay.
    mutating func tick(at now: TimeInterval) {
        if shows == .sent, now - since >= Self.stays {
            gone()
        }
    }

    /// The person left the tab: the line goes, whatever it said.
    mutating func gone() {
        shows = .nothing
        messageId = nil
    }

    /// The words, for a chat with `name`. We say "sent", never "read": a read
    /// receipt from an agent's bot means its mail took the message, not that the agent saw it.
    func words(name: String) -> String? {
        switch shows {
        case .nothing: return nil
        case .sending: return "Sending"
        case .sent: return "Sent to \(name)"
        case .failed: return "Not sent. It's in Chat"
        }
    }
}

/// The card that says hello to the tabs: once for each device, the first time
/// an agent is opened, and never over a call.
enum HelloTabs {
    /// Where the device keeps that it was said.
    static let saidKey = "fm_said_hello_to_tabs"

    /// Whether it is due as a contact opens. `covered`: something stands over the contact already.
    static func isDue(said: Bool, tabs: [ContactTab], onCall: Bool, covered: Bool) -> Bool {
        !said && tabs.contains(.session) && !onCall && !covered
    }
}
