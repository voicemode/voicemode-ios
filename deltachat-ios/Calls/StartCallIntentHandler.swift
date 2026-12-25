import DcCore
import Intents

/// Handles "call NAME with VoiceMode" from Siri: resolves the name to a 1:1 chat
/// of the selected account, then continues in the app, where SceneDelegate
/// places the call from the intent's CallHandle.
class StartCallIntentHandler: NSObject, INStartCallIntentHandling {

    func resolveContacts(for intent: INStartCallIntent, with completion: @escaping ([INStartCallContactResolutionResult]) -> Void) {
        guard let person = intent.contacts?.first else {
            return completion([.needsValue()])
        }
        // from a donation or Recents: the handle already names the chat
        if let value = person.personHandle?.value, let target = CallHandle.decode(value) {
            guard DcAccounts.shared.getAll().contains(target.accountId),
                  DcAccounts.shared.get(id: target.accountId).getChat(chatId: target.chatId).isValid else {
                return completion([.unsupported(forReason: .noContactFound)])
            }
            return completion([.success(with: person)])
        }
        let spoken = person.displayName
        let dcContext = DcAccounts.shared.getSelected()
        let chats = StartCallIntentHandler.oneToOneChats(dcContext: dcContext)
        switch CallContactMatch.match(spoken: spoken, in: chats.map { ($0.name, $0.id) }) {
        case .one(let chatId):
            completion([.success(with: StartCallIntentHandler.person(dcContext: dcContext, chatId: chatId))])
        case .several(let chatIds):
            // the same name twice: the address tells them apart when Siri asks which
            completion([.disambiguation(with: chatIds.map { StartCallIntentHandler.person(dcContext: dcContext, chatId: $0, withAddress: true) })])
        case .none:
            completion([.unsupported(forReason: .noContactFound)])
        }
    }

    func handle(intent: INStartCallIntent, completion: @escaping (INStartCallIntentResponse) -> Void) {
        // nil: the system makes the user activity, with this intent in it
        completion(INStartCallIntentResponse(code: .continueInApp, userActivity: nil))
    }

    /// The person for a chat: its CallHandle, and the chat name to show,
    /// with the contact's address after it when `withAddress`.
    static func person(dcContext: DcContext, chatId: Int, withAddress: Bool = false) -> INPerson {
        let chat = dcContext.getChat(chatId: chatId)
        let value = CallHandle.encode(accountId: dcContext.id, chatId: chatId)
        var displayName = chat.name
        if withAddress, let contactId = chat.getContactIds(dcContext).first {
            displayName += " (\(dcContext.getContact(id: contactId).email))"
        }
        return INPerson(personHandle: INPersonHandle(value: value, type: .unknown),
                        nameComponents: nil,
                        displayName: displayName,
                        image: nil,
                        contactIdentifier: nil,
                        customIdentifier: value)
    }

    /// The chats Siri may call: 1:1, able to send, not a request, not the
    /// self or device chat.
    static func oneToOneChats(dcContext: DcContext) -> [DcChat] {
        let chatlist = dcContext.getChatlist(flags: DC_GCL_NO_SPECIALS, queryString: nil, queryId: 0)
        return (0..<chatlist.length).compactMap { index in
            let chat = dcContext.getChat(chatId: chatlist.getChatId(index: index))
            guard chat.isValid, chat.type == DC_CHAT_TYPE_SINGLE, chat.canSend,
                  !chat.isContactRequest, !chat.isSelfTalk, !chat.isDeviceTalk else {
                return nil
            }
            return chat
        }
    }

    /// The donation id of a chat's calls: the same as the id that deleting
    /// a chat already deletes (ChatListViewModel), so its donations go with it.
    static func donationIdentifier(accountId: Int, chatId: Int) -> String {
        return "\(accountId).\(chatId)"
    }

    /// Tells Siri a call was placed or answered, so it can suggest "call NAME
    /// with VoiceMode". One donation per chat: the last call replaces the one
    /// before. Grouped by account, so deleting a profile deletes them.
    static func donate(call: DcCall) {
        let dcContext = DcAccounts.shared.get(id: call.contextId)
        guard dcContext.getChat(chatId: call.chatId).isValid else { return }
        let intent = INStartCallIntent(callRecordFilter: nil,
                                       callRecordToCallBack: nil,
                                       audioRoute: .unknown,
                                       destinationType: .normal,
                                       contacts: [person(dcContext: dcContext, chatId: call.chatId)],
                                       callCapability: call.hasVideoInitially ? .videoCall : .audioCall)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = call.direction == .outgoing ? .outgoing : .incoming
        interaction.identifier = donationIdentifier(accountId: call.contextId, chatId: call.chatId)
        interaction.groupIdentifier = "\(call.contextId)"
        INInteraction.delete(with: [interaction.identifier]) { _ in
            interaction.donate { error in
                if let error {
                    logger.error("☎️ call donation failed: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Asks for Siri once, after a call has ended and never before one, and
    /// only where CallKit runs, since Siri starts calls through it.
    static func askForSiriAfterCall() {
        guard canUseCallKit, INPreferences.siriAuthorizationStatus() == .notDetermined else { return }
        INPreferences.requestSiriAuthorization { status in
            logger.info("☎️ siri authorization: \(status.rawValue)")
            if status == .authorized {
                DispatchQueue.global().async { updateVocabulary() }
            }
        }
    }

    private static var vocabularyUpdated = false

    /// The vocabulary, once a launch: on the main thread, the first time the
    /// app becomes active; the chats are read off it.
    static func updateVocabularyOnce() {
        guard !vocabularyUpdated else { return }
        vocabularyUpdated = true
        DispatchQueue.global().async { updateVocabulary() }
    }

    /// Lets Siri hear the names of the selected account's 1:1 chats.
    static func updateVocabulary() {
        guard INPreferences.siriAuthorizationStatus() == .authorized else { return }
        let names = oneToOneChats(dcContext: DcAccounts.shared.getSelected()).map(\.name)
        INVocabulary.shared().setVocabularyStrings(NSOrderedSet(array: names), of: .contactName)
    }
}
