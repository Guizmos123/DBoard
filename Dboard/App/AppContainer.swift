import Observation

@MainActor
@Observable
final class AppContainer {
    let homeAssistantClient: HomeAssistantClientModel
    let tokenStore: any HomeAssistantTokenStore
    let configurationStore: HAConfigurationStore
    let entityStore: HAEntityStore
    let entityCatalog: EntityCatalog
    private let entitySyncCoordinator: EntitySyncCoordinator

    init(
        homeAssistantClient: HomeAssistantClientModel = HomeAssistantClientModel(),
        tokenStore: any HomeAssistantTokenStore = KeychainTokenStore(),
        configurationStore: HAConfigurationStore = HAConfigurationStore()
    ) {
        self.homeAssistantClient = homeAssistantClient
        self.tokenStore = tokenStore
        self.configurationStore = configurationStore
        let entityStore = HAEntityStore()
        let entityCatalog = EntityCatalog()
        self.entityStore = entityStore
        self.entityCatalog = entityCatalog
        let coordinator = EntitySyncCoordinator(
            client: homeAssistantClient, store: entityStore, catalog: entityCatalog
        )
        self.entitySyncCoordinator = coordinator
        coordinator.start()
    }

    func connectIfConfigured() async {
        guard homeAssistantClient.state.canStartConnection,
              let configuration = configurationStore.configuration,
              let token = try? await tokenStore.readToken() else { return }
        await homeAssistantClient.connect(configuration: configuration, token: token)
    }

    func applicationDidEnterBackground() async {
        await homeAssistantClient.suspend()
    }
}
