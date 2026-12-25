import Foundation

/// The one call button. It sits in the message box, which stands in the Chat
/// tab and in the Session tab. Guide and Artifacts have no box, and no button.
enum Soundwave {
    /// Nowhere; in the box, gold, and a tap rings; or in the same place, grey, while
    /// there is something to send, and deaf to a tap and to a long press.
    enum Place: Equatable { case none, inputBar, grey }

    /// Whether this chat can be called at all.
    static func callable(isMultiUser: Bool, isSelfTalk: Bool, isDeviceTalk: Bool,
                         canSend: Bool, isKeyContact: Bool) -> Bool {
        !isMultiUser && !isSelfTalk && !isDeviceTalk && canSend && isKeyContact
    }

    /// Where the button sits. At the box's right end it never leaves its place, the
    /// keyboard up or down, so the box keeps its width: Send comes in the microphone's
    /// place, and the button beside it is grey while there is something to send. It is
    /// nowhere without the message box (search and select put a bar of their own in its
    /// place) and while a sent message is edited. Chat and Session share the one box, so
    /// going between them is no new place.
    static func place(callable: Bool, tab: ContactTab, boxShown: Bool, draftCanSend: Bool, editingMessage: Bool) -> Place {
        guard callable, tab.hasBox, boxShown, !editingMessage else { return .none }
        return draftCanSend ? .grey : .inputBar
    }

    /// Keeps a tap from ringing by accident: for a short dead time after the
    /// button comes, turns gold or moves, after a send, or after a ring, it does
    /// not ring. After a send the microphone is deaf as long: it comes back right
    /// under the thumb that sent.
    ///
    /// Every `now` is a clock that only goes forward, in seconds. The caller
    /// passes it; nothing here reads a clock.
    struct Guard: Equatable {
        static let dead: TimeInterval = 1
        private(set) var place: Place = .none
        private var start: TimeInterval?
        private var sentAt: TimeInterval?

        /// The button is now at `place`. A new place starts the dead time.
        mutating func show(_ place: Place, at now: TimeInterval) {
            guard place != self.place else { return }
            self.place = place
            start = now
        }

        /// The box moved with the button in it, as the keyboard came, went or
        /// changed its height: the dead time starts again.
        mutating func moved(at now: TimeInterval) {
            start = now
        }

        /// A message was sent: the dead time starts again, the microphone's too.
        mutating func sent(at now: TimeInterval) {
            start = now
            sentAt = now
        }

        /// A tap rang: the dead time starts again, so the second tap of a
        /// double tap on the button itself places no second call.
        mutating func rang(at now: TimeInterval) {
            start = now
        }

        /// Whether a tap at `now` may ring.
        func rings(at now: TimeInterval) -> Bool {
            guard place == .inputBar, let start else { return false }
            return now - start >= Self.dead
        }

        /// Whether a tap on the microphone at `now` may open the recorder.
        func records(at now: TimeInterval) -> Bool {
            guard let sentAt else { return true }
            return now - sentAt >= Self.dead
        }
    }
}
