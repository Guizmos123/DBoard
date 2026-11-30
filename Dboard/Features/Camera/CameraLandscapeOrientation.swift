import SwiftUI
import UIKit

/// Defaults to the project's existing .all mask; restricts only the fullscreen video's scene.
@MainActor
final class CameraOrientationAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        guard let scene = window?.windowScene else { return .all }
        return CameraLandscapeOrientation.masks[scene.session.persistentIdentifier] ?? .all
    }
}

@MainActor
private enum CameraLandscapeOrientation {
    static var masks: [String: UIInterfaceOrientationMask] = [:]
    static var pendingRestore: [String: NSObjectProtocol] = [:]
    static func restorePortrait(in scene: UIWindowScene) {
        let id = scene.session.persistentIdentifier
        if let previous = pendingRestore.removeValue(forKey: id) { NotificationCenter.default.removeObserver(previous) }
        if scene.activationState == .foregroundActive {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
        } else {
            pendingRestore[id] = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak scene] _ in
                Task { @MainActor in
                    if let observer = pendingRestore.removeValue(forKey: id) { NotificationCenter.default.removeObserver(observer) }
                    guard let scene, masks[id] == nil else { return }
                    updateControllers(in: scene)
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
                }
            }
        }
    }
    static func updateControllers(in scene: UIWindowScene) {
        for window in scene.windows {
            var controller = window.rootViewController
            controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
            while let next = controller?.presentedViewController { controller = next }
            controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}

/// Gets the actual presentation's window scene; never chooses an unrelated connected scene.
struct CameraLandscapeOrientationBridge: UIViewControllerRepresentable {
    let onDenied: @MainActor () -> Void
    func makeUIViewController(context: Context) -> Controller { Controller(onDenied: onDenied) }
    func updateUIViewController(_ controller: Controller, context: Context) { }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.restore() }

    @MainActor final class Controller: UIViewController {
        private let onDenied: @MainActor () -> Void
        private weak var scene: UIWindowScene?
        init(onDenied: @escaping @MainActor () -> Void) { self.onDenied = onDenied; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard scene == nil, let scene = view.window?.windowScene else { return }
            self.scene = scene
            CameraLandscapeOrientation.masks[scene.session.persistentIdentifier] = .landscape
            CameraLandscapeOrientation.updateControllers(in: scene)
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { [weak self] _ in
                Task { @MainActor in self?.onDenied() }
            }
        }
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); restore() }
        func restore() {
            guard let scene else { return }
            self.scene = nil
            CameraLandscapeOrientation.masks.removeValue(forKey: scene.session.persistentIdentifier)
            CameraLandscapeOrientation.updateControllers(in: scene)
            CameraLandscapeOrientation.restorePortrait(in: scene)
        }
    }
}
