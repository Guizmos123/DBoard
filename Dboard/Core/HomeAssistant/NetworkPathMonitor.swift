import Foundation
import Network

enum NetworkPathStatus: Sendable { case available, unavailable }

nonisolated protocol NetworkPathMonitoring: Sendable {
    func updates() async -> AsyncStream<NetworkPathStatus>
    func cancel() async
}

actor NWPathMonitorService: NetworkPathMonitoring {
    private var monitor: NWPathMonitor?
    private var continuation: AsyncStream<NetworkPathStatus>.Continuation?

    func updates() -> AsyncStream<NetworkPathStatus> {
        let (stream, continuation) = AsyncStream.makeStream(of: NetworkPathStatus.self)
        self.continuation?.finish()
        self.continuation = continuation
        if monitor == nil {
            let monitor = NWPathMonitor()
            self.monitor = monitor
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.status == .satisfied ? .available : .unavailable)
            }
            monitor.start(queue: DispatchQueue(label: "com.app.dboard.network-path"))
        }
        return stream
    }

    func cancel() {
        continuation?.finish()
        continuation = nil
        monitor?.cancel()
        monitor = nil
    }
}

struct ReconnectPolicy: Sendable {
    let initialDelay: Duration
    let maximumDelay: Duration
    let jitterFraction: Double

    static let standard = Self(initialDelay: .seconds(1), maximumDelay: .seconds(30), jitterFraction: 0.2)
    static let immediate = Self(initialDelay: .zero, maximumDelay: .zero, jitterFraction: 0)

    func delay(forAttempt attempt: Int) -> Duration {
        let initial = initialDelay.secondsValue
        let maximum = maximumDelay.secondsValue
        let base = min(maximum, initial * pow(2, Double(max(0, attempt))))
        return .seconds(max(0, base + base * jitterFraction * Double.random(in: -1...1)))
    }
}

private extension Duration {
    var secondsValue: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
