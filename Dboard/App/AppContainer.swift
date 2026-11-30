import Observation

@MainActor
@Observable
final class AppContainer {
    let homeAssistantClient: HomeAssistantClientModel
    let tokenStore: any HomeAssistantTokenStore
    let configurationStore: HAConfigurationStore
    let entityStore: HAEntityStore
    let catalogAccess: HAEntityCatalogAccess
    let entityDiagnostics: HAOperationalEntityFilter
    let entityCatalog: EntityCatalog
    let lightingCommands: LightingCommandCoordinator
    let commandClient: HACommandClient
    let calendarPool: HACalendarSubscriptionPool
    private let foregroundCoordinator = AppForegroundCoordinator()
    let cameraImageClient: HACameraImageClient
    let themeManager: ThemeManager
    let homeOverviewPreferences: HomeOverviewPreferencesStore
    let pageStore: DashboardPageStore
    let notificationSettings: AppNotificationSettings
    let activityCenterStore: ActivityCenterStore
    private let entitySyncCoordinator: EntitySyncCoordinator
    private let activitySyncCoordinator: HomeAssistantActivityCoordinator

    init(
        homeAssistantClient: HomeAssistantClientModel = HomeAssistantClientModel(),
        tokenStore: any HomeAssistantTokenStore = KeychainTokenStore(),
        configurationStore: HAConfigurationStore = HAConfigurationStore(),
        themeManager: ThemeManager = ThemeManager(),
        pageStore: DashboardPageStore = DashboardPageStore()
    ) {
        let signpost = DBoardPerformance.begin("ContainerInit")
        defer { DBoardPerformance.end("ContainerInit", signpost) }
        self.homeAssistantClient = homeAssistantClient
        self.tokenStore = tokenStore
        self.configurationStore = configurationStore
        self.themeManager = themeManager
        let overviewPreferences = HomeOverviewPreferencesStore()
        self.homeOverviewPreferences = overviewPreferences
        self.pageStore = pageStore
        let activityStore = ActivityCenterStore()
        self.activityCenterStore = activityStore
        self.notificationSettings = AppNotificationSettings(store: activityStore)
        let entityStore = HAEntityStore()
        let entityCatalog = EntityCatalog()
        self.entityStore = entityStore
        self.entityCatalog = entityCatalog
        self.catalogAccess = HAEntityCatalogAccess(client: homeAssistantClient, catalog: entityCatalog, operationalStore: entityStore)
        self.lightingCommands = LightingCommandCoordinator(connection: homeAssistantClient, store: entityStore)
        self.commandClient = HACommandClient(connection: homeAssistantClient, store: entityStore)
        self.cameraImageClient = HACameraImageClient(tokenStore: tokenStore)
        let coordinator = EntitySyncCoordinator(
            client: homeAssistantClient, store: entityStore, catalog: entityCatalog,
            scope: { [preferences = overviewPreferences, pageStore, entityStore] in
                HAOperationalEntityScope.configured(preferences: preferences.preferences,
                    pages: pageStore.pages, retainedIDs: entityStore.retainedEntityIDs)
            }
        )
        self.entityDiagnostics = coordinator.filter
        self.entitySyncCoordinator = coordinator
        let calendarPool = HACalendarSubscriptionPool(connection: homeAssistantClient)
        self.calendarPool = calendarPool
        let activityCoordinator = HomeAssistantActivityCoordinator(
            client: homeAssistantClient, entityStore: entityStore,
            activityStore: activityCenterStore, calendarPool: calendarPool
        )
        self.activitySyncCoordinator = activityCoordinator
        coordinator.start()
        activityCoordinator.start()
    }

    func applicationDidEnterForeground() async {
        await foregroundCoordinator.run(
            connection: { [self] in await connectIfConfigured() },
            authorization: { [notificationSettings] in await notificationSettings.refreshAuthorization() }
        )
    }

    func connectIfConfigured() async {
        guard !Task.isCancelled else { return }
        if homeAssistantClient.state == .connected {
            activitySyncCoordinator.refreshForForeground()
            return
        }
        guard homeAssistantClient.state.canStartConnection,
              let configuration = configurationStore.configuration,
              let token = try? await tokenStore.readToken() else { return }
        guard !Task.isCancelled else { return }
        await homeAssistantClient.connect(configuration: configuration, token: token)
        guard !Task.isCancelled else { return }
        activitySyncCoordinator.refreshForForeground()
    }

    func applicationDidEnterBackground() async {
        await foregroundCoordinator.suspend { [homeAssistantClient] in await homeAssistantClient.suspend() }
    }
}
