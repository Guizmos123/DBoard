import Testing
@testable import Dboard

struct HLSPlaybackDiagnosticsTests {
    @Test func frameNegotiationOrClockAloneCannotConfirmLive() {
        var clockOnly = HLSPlaybackEvidence()
        clockOnly.setRunning(true)
        clockOnly.sample(0); clockOnly.sample(1)
        #expect(!clockOnly.confirmed)
        var evidence = HLSPlaybackEvidence()
        evidence.frame()
        #expect(!evidence.confirmed)
        evidence.sample(0); evidence.sample(1)
        #expect(!evidence.confirmed)
        evidence.setRunning(true)
        #expect(!evidence.confirmed)
        evidence.sample(2)
        #expect(evidence.confirmed)
    }
    @Test func unchangedClockCannotConfirmLiveAndBufferingRevokesIt() {
        var evidence = HLSPlaybackEvidence()
        evidence.frame(); evidence.setRunning(true)
        evidence.sample(10); evidence.sample(10)
        #expect(!evidence.confirmed)
        evidence.sample(11)
        #expect(evidence.confirmed)
        evidence.sample(11)
        #expect(!evidence.confirmed)
        evidence.sample(12)
        #expect(evidence.confirmed)
        evidence.setRunning(false)
        #expect(!evidence.confirmed)
        evidence.setRunning(true)
        evidence.sample(12)
        #expect(!evidence.confirmed)
        evidence.sample(13)
        #expect(evidence.confirmed)
    }
    @Test func relayErrorCategoriesContainNoServerDiagnostics() {
        #expect(HLSRelayError.unsupported.playbackCategory == .playlist)
        #expect(HLSRelayError.unsafeURL.playbackCategory == .relay)
        #expect(HLSRelayError.upstream.playbackCategory == .network)
    }
}
