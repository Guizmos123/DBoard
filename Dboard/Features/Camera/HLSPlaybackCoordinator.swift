import AVFoundation
import Foundation
import Observation

nonisolated enum HLSPlaybackFailure: LocalizedError, Equatable, Sendable {
    case negotiation(HACameraVideoError), networkProtectionRequired, disconnected, sessionChanged, playback, delivery(HLSPlaybackErrorCategory)
    var errorDescription: String? {
        switch self {
        case let .negotiation(error): error.errorDescription
        case .networkProtectionRequired: "La protection réseau du flux doit être configurée avant la lecture."
        case .disconnected: "Home Assistant déconnecté."
        case .sessionChanged: "La session Home Assistant a changé. Relancez la lecture."
        case .playback: "La vidéo n’a pas pu être lue."
        case let .delivery(category): "Échec vidéo · \(category.rawValue)"
        }
    }
}

nonisolated enum HLSPlaybackState: Equatable, Sendable {
    case stopped, negotiating, loading, playing, failed(HLSPlaybackFailure)
}

/// Implement only when the delivery boundary enforces playlist/segment/key origins and
/// redirects for the WHOLE live session, not just a one-time manifest preflight.
@MainActor
protocol HLSPlaybackDeliveryPolicy: AnyObject {
    func open(_ stream: HACameraHLSStream) async throws -> any HLSPlaybackDeliverySession
}

/// Native AVPlayer alone cannot prove an exhaustive media-request allowlist.
/// No implicit opt-in or "trust this URL" flag is provided by the production component.
@MainActor
final class UnverifiedHLSDeliveryPolicy: HLSPlaybackDeliveryPolicy {
    func open(_ stream: HACameraHLSStream) async throws -> any HLSPlaybackDeliverySession {
        throw HLSPlaybackFailure.networkProtectionRequired
    }
}

/// URL is sensitive and memory-only. Close must cancel local delivery immediately.
@MainActor
protocol HLSPlaybackDeliverySession: AnyObject {
    var playbackURL: URL? { get }
    func close()
    func closeAndWait() async
    func observeFailure(_ handler: @escaping @MainActor @Sendable (HLSPlaybackErrorCategory) -> Void)
}

extension HLSPlaybackDeliverySession {
    func observeFailure(_ handler: @escaping @MainActor @Sendable (HLSPlaybackErrorCategory) -> Void) { }
}

nonisolated enum HLSPlaybackSignal: Sendable { case ready, waiting, playing, firstFrame, failed, progress(Double) }

@MainActor
protocol HLSPlaybackBackend: AnyObject {
    var player: AVPlayer? { get }
    func prepare(url: URL, signal: @escaping @MainActor @Sendable (HLSPlaybackSignal) -> Void) throws
    func play()
    func stop()
    func setSoundEnabled(_ enabled: Bool) throws
}

/// Explicit start only; at most one owner across all instances.
@MainActor
@Observable
final class HLSPlaybackCoordinator {
    private(set) var state: HLSPlaybackState = .stopped
    private(set) var cameraID: String?
    private(set) var soundEnabled = false
    private(set) var diagnosticStep: HLSPlaybackStep = .stopped
    @ObservationIgnored private var startupSignpost: UInt64?
    private(set) var startupComplete = false
    private(set) var startupSeconds: Double?
    private(set) var playbackSeconds: Double?
    private(set) var errorCategory: HLSPlaybackErrorCategory?
    private(set) var failedAt: HLSPlaybackStep?
    @ObservationIgnored private var startupInstant: ContinuousClock.Instant?
    @ObservationIgnored private var evidence = HLSPlaybackEvidence()
    private static weak var owner: HLSPlaybackCoordinator?
    @ObservationIgnored private let client: HACameraVideoClient
    @ObservationIgnored private let connection: any HAEntityCommanding
    @ObservationIgnored private let delivery: any HLSPlaybackDeliveryPolicy
    @ObservationIgnored private let backend: any HLSPlaybackBackend
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var loadingTimeout: Task<Void, Never>?
    @ObservationIgnored private var sessionTask: Task<Void, Never>?
    @ObservationIgnored private var deliverySession: (any HLSPlaybackDeliverySession)?
    @ObservationIgnored private var cleanupTask: Task<Void, Never>?
    @ObservationIgnored private var stream: HACameraHLSStream?

    var player: AVPlayer? { backend.player }
    /// Changes with every start/stop, including when reusing the same camera.
    var renderID: UUID { generation }

    init(client: HACameraVideoClient, connection: any HAEntityCommanding,
         delivery: any HLSPlaybackDeliveryPolicy = UnverifiedHLSDeliveryPolicy(),
         backend: any HLSPlaybackBackend = NativeHLSPlaybackBackend()) {
        self.client = client; self.connection = connection
        self.delivery = delivery; self.backend = backend
    }

    func start(cameraID: String) {
        stop()
        Self.owner?.stop()
        Self.owner = self
        self.cameraID = cameraID
        state = .negotiating
        diagnosticStep = .negotiating
        DBoardPerformance.end("HLSStartup", startupSignpost)
        startupSignpost = DBoardPerformance.begin("HLSStartup")
        startupInstant = ContinuousClock().now
        startupSeconds = nil; playbackSeconds = nil; errorCategory = nil; failedAt = nil
        let ticket = generation
        guard let session = connection.activeSessionID else { fail(.disconnected); return }
        watchSession(session, ticket: ticket)
        let cleanup = cleanupTask
        startTask = Task { [weak self, client, delivery] in
            var opened: (any HLSPlaybackDeliverySession)?
            do {
                await cleanup?.value
                try Task.checkCancellation()
                let stream = try await client.hlsStream(entityID: cameraID)
                try Task.checkCancellation()
                guard self?.generation == ticket else { return }
                self?.updateStartupDuration()
                self?.diagnosticStep = .relay
                self?.state = .loading
                let session = try await delivery.open(stream)
                opened = session
                try Task.checkCancellation()
                guard let self, self.generation == ticket else {
                    session.close(); await session.closeAndWait(); return
                }
                guard client.isCurrent(stream), let localURL = session.playbackURL else {
                    session.close(); await session.closeAndWait(); self.fail(.sessionChanged); return
                }
                self.deliverySession = session
                opened = nil
                self.stream = stream
                session.observeFailure { [weak self] category in
                    guard let self, self.generation == ticket else { return }
                    self.fail(.delivery(category))
                }
                self.diagnosticStep = .player
                self.updateStartupDuration()
                let playerSignpost = DBoardPerformance.begin("PlayerPrepare")
                defer { DBoardPerformance.end("PlayerPrepare", playerSignpost) }
                try self.backend.prepare(url: localURL) { [weak self] signal in
                    self?.receive(signal, ticket: ticket)
                }
                guard self.generation == ticket else { return }
                self.state = .loading
                self.diagnosticStep = .firstFrame
                self.scheduleLoadingTimeout(ticket)
                self.backend.play()
            } catch is CancellationError {
                opened?.close()
                await opened?.closeAndWait()
                guard let self, self.generation == ticket else { return }
                self.stop()
            } catch {
                opened?.close()
                await opened?.closeAndWait()
                guard let self, self.generation == ticket else { return }
                if let error = error as? HACameraVideoError { self.fail(.negotiation(error)) }
                else if let error = error as? HLSRelayError { self.fail(.delivery(error.playbackCategory)) }
                else if let error = error as? HLSPlaybackFailure { self.fail(error) }
                else { self.fail(.playback) }
            }
        }
    }

    func stop() {
        DBoardPerformance.end("HLSStartup", startupSignpost); startupSignpost = nil
        generation = UUID()
        startTask?.cancel(); startTask = nil
        sessionTask?.cancel(); sessionTask = nil
        loadingTimeout?.cancel(); loadingTimeout = nil
        backend.stop()
        let session = deliverySession
        deliverySession = nil
        session?.close()
        if session != nil {
            let previous = cleanupTask
            cleanupTask = Task { await previous?.value; await session?.closeAndWait() }
        }
        stream = nil; cameraID = nil; evidence = HLSPlaybackEvidence(); soundEnabled = false
        diagnosticStep = .stopped; startupInstant = nil; startupComplete = false
        startupSeconds = nil; playbackSeconds = nil; errorCategory = nil; failedAt = nil
        state = .stopped
        if Self.owner === self { Self.owner = nil }
    }

    /// Future explicit audio action; nothing enables sound at startup.
    func setSoundEnabled(_ enabled: Bool) {
        guard stream != nil else { return }
        do { try backend.setSoundEnabled(enabled); soundEnabled = enabled }
        catch { fail(.playback) }
    }

    func firstFrameDisplayed(renderID: UUID) {
        receive(.firstFrame, ticket: renderID)
    }

    private func receive(_ signal: HLSPlaybackSignal, ticket: UUID) {
        guard ticket == generation, let stream else { return }
        guard client.isCurrent(stream) else { fail(.sessionChanged); return }
        updateStartupDuration()
        switch signal {
        case .failed: fail(.playback); return
        case .firstFrame: evidence.frame()
        case .ready: break
        case .waiting:
            evidence.setRunning(false)
            diagnosticStep = .buffering
        case .playing: evidence.setRunning(true)
        case let .progress(seconds):
            evidence.sample(seconds)
            playbackSeconds = evidence.seconds
        }
        if evidence.confirmed {
            state = .playing
            diagnosticStep = .playing
            DBoardPerformance.end("HLSStartup", startupSignpost); startupSignpost = nil
            startupComplete = true
            startupInstant = nil // Freeze startup duration at first confirmed playback.
            loadingTimeout?.cancel(); loadingTimeout = nil
        } else {
            state = .loading
            if diagnosticStep != .buffering { diagnosticStep = .firstFrame }
            scheduleLoadingTimeout(ticket)
        }
    }

    private func updateStartupDuration() {
        guard let start = startupInstant else { return }
        let components = start.duration(to: ContinuousClock().now).components
        startupSeconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private func scheduleLoadingTimeout(_ ticket: UUID) {
        guard loadingTimeout == nil else { return }
        loadingTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, self.generation == ticket else { return }
            self.fail(.playback)
        }
    }

    private func fail(_ failure: HLSPlaybackFailure) {
        DBoardPerformance.end("HLSStartup", startupSignpost); startupSignpost = nil
        updateStartupDuration()
        let duration = startupSeconds
        let completed = startupComplete
        let seconds = playbackSeconds
        let step = diagnosticStep
        let category: HLSPlaybackErrorCategory
        switch failure {
        case let .delivery(value): category = value
        case .disconnected, .sessionChanged: category = .network
        case .networkProtectionRequired: category = .relay
        case let .negotiation(error):
            category = [.timeout, .disconnected, .transport].contains(error) ? .network : .negotiation
        case .playback: category = .avPlayer
        }
        stop()
        startupSeconds = duration; startupComplete = completed; playbackSeconds = seconds
        diagnosticStep = .failed; failedAt = step; errorCategory = category
        state = .failed(failure)
    }

    private func watchSession(_ expected: UUID, ticket: UUID) {
        sessionTask = Task { [weak self, connection] in
            for await event in connection.sessionEvents() {
                guard !Task.isCancelled, let self, self.generation == ticket else { return }
                switch event {
                case let .disconnected(id) where id == expected: self.fail(.disconnected); return
                case let .authenticated(id) where id != expected: self.fail(.sessionChanged); return
                default: break
                }
            }
        }
    }
}
