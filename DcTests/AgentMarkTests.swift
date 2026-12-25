import Foundation
import Testing
@testable import deltachat_ios

struct AgentMarkTests {
    @Test func theWordsAlone() {
        #expect(AgentMark.saysAgent(status: "Agent on VoiceMode"))
    }

    @Test func leadingSpaceAnyCaseAndMoreAfter() {
        #expect(AgentMark.saysAgent(status: "  agent on voicemode. Ada, Sam's"))
        #expect(AgentMark.saysAgent(status: "\nAGENT ON VOICEMODE\nsecond line"))
    }

    @Test func anEmptyStatusSaysNothing() {
        #expect(!AgentMark.saysAgent(status: ""))
    }

    @Test func aLetterOrADigitAfterTheWordsIsAnotherWord() {
        #expect(!AgentMark.saysAgent(status: "Agent on VoiceModes"))
        #expect(!AgentMark.saysAgent(status: "Agent on VoiceMode2"))
    }

    @Test func theWordsMustComeFirstAndBeExact() {
        #expect(!AgentMark.saysAgent(status: "An Agent on VoiceMode"))
        // the words later on, with a space where they would end had they come first
        #expect(!AgentMark.saysAgent(status: "Friend of an Agent on VoiceMode"))
        #expect(!AgentMark.saysAgent(status: "Agent on Voice Mode"))
    }

    @Test func aBotIsAnAgentWhateverItsStatus() {
        #expect(AgentMark.isAgent(isBot: true, status: ""))
    }

    @Test func theStatusMakesAnAgent() {
        #expect(AgentMark.isAgent(isBot: false, status: "Agent on VoiceMode"))
    }

    @Test func neitherBotNorWords() {
        #expect(!AgentMark.isAgent(isBot: false, status: "Hello"))
    }
}
