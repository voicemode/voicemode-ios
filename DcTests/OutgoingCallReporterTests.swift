import CallKit
import Testing
@testable import deltachat_ios

/// What the system is told of an outgoing call. CallKit itself does not run on
/// the simulator (canUseCallKit), so the provider and the action are spies.
struct OutgoingCallReporterTests {
    private final class SpyProvider: CXProvider {
        var said: [String] = []

        init() {
            super.init(configuration: CXProviderConfiguration())
        }

        override func reportOutgoingCall(with uuid: UUID, startedConnectingAt date: Date?) {
            said.append("connecting \(uuid)")
        }

        override func reportOutgoingCall(with uuid: UUID, connectedAt date: Date?) {
            said.append("connected \(uuid)")
        }
    }

    private final class SpyStart: CXStartCallAction {
        var answers: [String] = []

        override func fulfill() {
            answers.append("fulfilled")
        }

        override func fail() {
            answers.append("failed")
        }
    }

    private let provider = SpyProvider()
    private let reporter = OutgoingCallReporter()

    private func start(_ uuid: UUID) -> SpyStart {
        return SpyStart(call: uuid, handle: CXHandle(type: .generic, value: "1:12"))
    }

    @Test func theCallBeingPlacedIsAnsweredThenConnectsOnce() {
        let uuid = UUID()
        let action = start(uuid)
        reporter.start(action, current: uuid, provider: provider)
        #expect(action.answers == ["fulfilled"])
        #expect(provider.said == ["connecting \(uuid)"])

        reporter.connected(uuid, provider: provider)
        reporter.connected(uuid, provider: provider)
        #expect(provider.said == ["connecting \(uuid)", "connected \(uuid)"])
    }

    @Test(arguments: [nil, UUID()])
    func aCallThatIsNotTheCurrentOneIsRefused(current: UUID?) {
        let uuid = UUID()
        let action = start(uuid)
        reporter.start(action, current: current, provider: provider)
        #expect(action.answers == ["failed"])
        reporter.connected(uuid, provider: provider)
        #expect(provider.said.isEmpty)
    }

    @Test func aCallTheSystemNeverStartedIsNotReported() {
        reporter.connected(UUID(), provider: provider)
        #expect(provider.said.isEmpty)
    }

    /// The delegate must have the method at all: without it nobody answers.
    @Test func theManagerTakesTheSystemsStart() {
        #expect(CallManager.shared.responds(to: NSSelectorFromString("provider:performStartCallAction:")))
    }

    @Test func whatWeDoNotAnswerIsNotOffered() {
        let update = CXCallUpdate()
        update.supportsHolding = true
        update.supportsGrouping = true
        update.supportsUngrouping = true
        update.supportsDTMF = true
        update.refuseWhatWeDoNotAnswer()
        #expect(!update.supportsHolding && !update.supportsGrouping)
        #expect(!update.supportsUngrouping && !update.supportsDTMF)
    }
}
