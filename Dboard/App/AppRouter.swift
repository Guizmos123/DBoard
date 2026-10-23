import Observation

@MainActor
@Observable
final class AppRouter {
    enum Destination: Hashable {
        case settings
    }

    var path: [Destination] = []

    func showSettings() {
        path.append(.settings)
    }
}
