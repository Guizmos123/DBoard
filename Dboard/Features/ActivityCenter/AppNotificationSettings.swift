import Observation
import UserNotifications

/// System permissions and icon badge only. ActivityCenterStore remains the count authority.
@MainActor
@Observable
final class AppNotificationSettings {
    private(set) var authorizationStatus: UNAuthorizationStatus?
    private(set) var badgeSetting: UNNotificationSetting?
    private(set) var isRequesting = false
    private(set) var authorizationError: String?
    private(set) var badgeError: String?
    private let store: ActivityCenterStore
    private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private var refreshRevision = 0
    @ObservationIgnored private var badgeRevision = 0
    @ObservationIgnored private var badgeTask: Task<Void, Never>?

    init(store: ActivityCenterStore) {
        self.store = store
        observeCount()
    }

    var message: String? { authorizationError ?? badgeError }

    var authorizationTitle: String {
        guard let authorizationStatus else { return "Vérification…" }
        switch authorizationStatus {
        case .authorized: return "Autorisées"
        case .denied: return "Refusées"
        case .notDetermined: return "Non demandées"
        case .provisional: return "Provisoires"
        case .ephemeral: return "Temporaires"
        @unknown default: return "Statut système non reconnu"
        }
    }

    var badgeTitle: String {
        guard let badgeSetting else { return "Vérification…" }
        switch badgeSetting {
        case .enabled: return "Autorisés"
        case .disabled: return "Désactivés dans iOS"
        case .notSupported: return "Non pris en charge"
        @unknown default: return "Statut système non reconnu"
        }
    }

    func refreshAuthorization() async {
        let signpost = DBoardPerformance.begin("NotificationAuthorization")
        defer { DBoardPerformance.end("NotificationAuthorization", signpost) }
        refreshRevision += 1
        let revision = refreshRevision
        let settings = await center.notificationSettings()
        guard revision == refreshRevision else { return }
        authorizationStatus = settings.authorizationStatus
        badgeSetting = settings.badgeSetting
        scheduleBadgeUpdate()
    }

    func requestAuthorization() async {
        guard !isRequesting else { return }
        isRequesting = true
        defer { isRequesting = false }
        await refreshAuthorization()
        guard authorizationStatus == .notDetermined else { return }
        authorizationError = nil
        do {
            // No push, sounds or system alerts are implemented; request badges only.
            _ = try await center.requestAuthorization(options: [.badge])
        } catch {
            authorizationError = "Impossible de demander l’autorisation iOS. Réessaie depuis cette page."
        }
        await refreshAuthorization()
    }

    private func observeCount() {
        withObservationTracking {
            _ = store.countedActivityCount(now: .now)
            _ = store.preferencesStore.preferences.showsAppIconBadge
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeCount()
            }
        }
        scheduleBadgeUpdate()
    }

    private func scheduleBadgeUpdate() {
        guard authorizationStatus != nil else { return }
        badgeRevision += 1
        guard badgeTask == nil else { return }
        // Serialize writes: a slow older request must never overwrite a newer count.
        badgeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { badgeTask = nil }
            while true {
                let revision = badgeRevision
                let count = store.preferencesStore.preferences.showsAppIconBadge
                    && badgeSetting == .enabled
                    ? store.countedActivityCount(now: .now) : 0
                do {
                    try await center.setBadgeCount(count)
                    badgeError = nil
                } catch {
                    badgeError = "Le badge iOS n’a pas pu être actualisé. Vérifie les réglages système."
                }
                if revision == badgeRevision { return }
            }
        }
    }
}
