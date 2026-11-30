import Foundation

/// One foreground operation; background shutdown is a barrier before a new one.
@MainActor
final class AppForegroundCoordinator {
    private var generation = UUID()
    private var work: Task<Void, Never>?
    private var shutdown: Task<Void, Never>?

    func run(connection: @escaping @MainActor () async -> Void,
             authorization: @escaping @MainActor () async -> Void) async {
        await run {
            async let authorizationResult: Void = authorization()
            await connection()
            await authorizationResult
        }
    }

    func run(_ operation: @escaping @MainActor () async -> Void) async {
        let ticket = generation
        if let shutdown { await shutdown.value }
        guard generation == ticket, !Task.isCancelled else { return }
        if let work { await work.value; return }
        let task = Task {
            guard !Task.isCancelled else { return }
            await operation()
        }
        work = task
        await task.value
        if generation == ticket { work = nil }
    }

    func suspend(_ operation: @escaping @MainActor () async -> Void) async {
        generation = UUID()
        work?.cancel(); work = nil
        if let shutdown { await shutdown.value; return }
        let task = Task { await operation() }
        shutdown = task
        await task.value
        shutdown = nil
    }
}
