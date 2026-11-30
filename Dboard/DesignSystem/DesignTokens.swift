import SwiftUI

nonisolated enum SurfaceFill: Equatable, Sendable { case thinMaterial, regularMaterial, opaque }
nonisolated enum MaterialStyle: Sendable {
    case standard, graph, opaque
    func resolved(reduceTransparency: Bool) -> SurfaceFill {
        if reduceTransparency || self == .opaque { return .opaque }
        return self == .graph ? .regularMaterial : .thinMaterial
    }
}
nonisolated enum CardVisualState: Sendable { case active, inactive, unavailable }

nonisolated enum AnimationTokens {
    static let state = Animation.easeInOut(duration: 0.25)
    static let card = Animation.spring(duration: 0.38, bounce: 0.16)
    static let gauge = Animation.easeOut(duration: 0.45)
    static let graph = Animation.easeOut(duration: 0.60)
}

nonisolated enum LayoutTokens {
    static let cardRadius: CGFloat = 24
    static let cardPadding: CGFloat = 18
    static let controlMinimumHeight: CGFloat = 48
}
