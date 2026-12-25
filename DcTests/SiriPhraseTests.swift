import Foundation
import Testing

/// Apple wants an example phrase for each intent Siri may use, in each
/// language of the app (ITMS-90626).
struct SiriPhraseTests {
    static let languages = Bundle.main.localizations.filter { $0 != "Base" }

    @Test func theAppHasItsLanguages() {
        #expect(Self.languages.count >= 50)
    }

    @Test(arguments: languages) func everyIntentHasAPhrase(language: String) throws {
        let intents = try #require(Bundle.main.object(forInfoDictionaryKey: "INIntentsSupported") as? [String])
        let folder = try #require(Bundle.main.url(forResource: language, withExtension: "lproj"))
        let words = try #require(NSDictionary(contentsOf: folder.appendingPathComponent("AppIntentVocabulary.plist")))
        let phrases = try #require(words["IntentPhrases"] as? [[String: Any]])
        for intent in intents {
            let examples = phrases.first { $0["IntentName"] as? String == intent }?["IntentExamples"] as? [String]
            #expect(examples?.contains { $0.contains("VoiceMode") } == true)
        }
    }
}
