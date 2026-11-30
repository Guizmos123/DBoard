import AVFoundation
import Foundation

/// AVFoundation's private network stack is NOT replaced by the snapshots URLSession.
/// The coordinator must obtain a delivery-policy validation before creating this backend's item.
@MainActor
final class NativeHLSPlaybackBackend: HLSPlaybackBackend {
    private(set) var player: AVPlayer?
    private var timeObservation: Any?
    private var asset: AVURLAsset?
    private var observations: [NSKeyValueObservation] = []
    private var notification: NSObjectProtocol?
    private var signal: (@MainActor @Sendable (HLSPlaybackSignal) -> Void)?
    private var generation = UUID()

    func prepare(url: URL, signal: @escaping @MainActor @Sendable (HLSPlaybackSignal) -> Void) throws {
        stop()
        let ticket = generation
        self.signal = signal
        let restrictions: AVAssetReferenceRestrictions = [.forbidCrossSiteReference, .forbidRemoteReferenceToLocal, .forbidLocalReferenceToRemote]
        let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: restrictions.rawValue)])
        let item = AVPlayerItem(asset: asset)
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        self.asset = asset
        self.player = player
        observations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let value: HLSPlaybackSignal
            switch item.status {
            case .readyToPlay: value = .ready
            case .failed: value = .failed
            default: return
            }
            Task { @MainActor in self?.emit(value, ticket: ticket) }
        })
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let value: HLSPlaybackSignal = player.timeControlStatus == .playing ? .playing : .waiting
            Task { @MainActor in self?.emit(value, ticket: ticket) }
        })
        // AVPlayer media-clock observation, not a Timer or network polling. Removed on stop.
        timeObservation = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] time in
            let seconds = time.seconds
            guard seconds.isFinite else { return }
            Task { @MainActor in self?.emit(.progress(seconds), ticket: ticket) }
        }
        notification = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.emit(.failed, ticket: ticket) }
        }
    }

    func play() {
        // Muting alone does not define audio-session mixing behaviour on iOS 26.
        // Ambient playback mixes with other audio, obeys silent/lock state, and never
        // explicitly activates a session or claims playback priority over a call.
        do {
            try configureMixingAudio()
            player?.play()
        } catch { signal?(.failed) }
    }

    func setSoundEnabled(_ enabled: Bool) throws {
        if enabled { try configureMixingAudio() }
        player?.isMuted = !enabled
    }

    func stop() {
        generation = UUID()
        signal = nil
        observations.forEach { $0.invalidate() }; observations.removeAll()
        if let notification { NotificationCenter.default.removeObserver(notification) }
        notification = nil
        if let timeObservation { player?.removeTimeObserver(timeObservation) }
        timeObservation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        asset?.cancelLoading()
        player = nil; asset = nil
    }

    private func configureMixingAudio() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.ambient, mode: .default)
        // Do not call setActive, override routes, or deactivate another component's session.
    }
    private func emit(_ value: HLSPlaybackSignal, ticket: UUID) {
        guard generation == ticket else { return }
        signal?(value)
    }
}
