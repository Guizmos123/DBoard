import Foundation
import Observation

nonisolated struct HomeCameraAssociation: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var motionEntityID: String
    var cameraEntityID: String
    var isEnabled: Bool
    var priority: Int

    init(
        id: UUID = UUID(), name: String, motionEntityID: String,
        cameraEntityID: String, isEnabled: Bool = true, priority: Int
    ) {
        self.id = id
        self.name = name
        self.motionEntityID = motionEntityID
        self.cameraEntityID = cameraEntityID
        self.isEnabled = isEnabled
        self.priority = priority
    }
}

nonisolated struct HomeOverviewPreferences: Codable, Equatable, Sendable {
    var showsLights = true
    var showsOpenings = true
    var showsAlarm = true
    var showsCameras = true
    var showsWeather = true
    var showsIndoorClimate = true
    var showsEnergy = false

    var lightsGroupID = "group.lumiere_2"
    var doorsGroupID = "group.porte"
    var windowsGroupID = "group.fenetre"
    var alarmEntityID = "alarm_control_panel.alarmo"
    var mediaPlayerEntityID = "media_player.apple_tv_4k"
    var artworkMediaPlayerEntityID = "media_player.apple_tv_4k"
    var weatherEntityID = "weather.ozan"
    var outdoorTemperatureEntityID = "sensor.weather_temperature"
    var indoorTemperatureEntityID = "sensor.temperature_salon"
    var humidityEntityID = "sensor.humidite_salon"
    var currentPowerEntityID = "sensor.ecu_current_power"
    var todayEnergyEntityID = "sensor.ecu_today_energy"
    var showsAdditionalOpenings = true
    var additionalOpeningIDs = ["binary_sensor.garage_usl", "binary_sensor.portail_usl", "binary_sensor.garage"]
    var includedLightIDs: [String] = []
    var excludedLightIDs: [String] = []
    var includedDoorIDs: [String] = []
    var includedWindowIDs: [String] = []

    var cameraAssociations: [HomeCameraAssociation] = Self.defaultCameraAssociations
    var defaultCameraID = "camera.doorbell_high"
    var automaticallyFocusesDetectedCamera = true
    var detectionHighlightSeconds = 15
    var contextualAnimations = true

    static let defaults = Self()
    static let allowedDetectionDurations = [15, 30, 60]
    static let defaultCameraAssociations: [HomeCameraAssociation] = [
        .init(name: "Caméra 1", motionEntityID: "binary_sensor.cam1_motion", cameraEntityID: "camera.cam1_high", priority: 1),
        .init(name: "Caméra 2", motionEntityID: "binary_sensor.cam2_motion", cameraEntityID: "camera.cam2_high", priority: 2),
        .init(name: "Caméra 3", motionEntityID: "binary_sensor.cam3_motion", cameraEntityID: "camera.cam3_high", priority: 3),
        .init(name: "Caméra 4", motionEntityID: "binary_sensor.cam4_motion", cameraEntityID: "camera.cam4_high", priority: 4),
        .init(name: "Caméra 5", motionEntityID: "binary_sensor.cam5_motion", cameraEntityID: "camera.cam5_high", priority: 5),
        .init(name: "Caméra 6", motionEntityID: "binary_sensor.cam6_motion", cameraEntityID: "camera.cam6_high", priority: 6),
        .init(name: "Caméra 7", motionEntityID: "binary_sensor.cam7_motion", cameraEntityID: "camera.cam7_high", priority: 7),
        .init(name: "Caméra 8", motionEntityID: "binary_sensor.cam8_motion", cameraEntityID: "camera.cam8_high", priority: 8),
        .init(name: "Sonnette", motionEntityID: "binary_sensor.dalg_doorbell_motion", cameraEntityID: "camera.doorbell_high", priority: 0)
    ]

    init() {}

    fileprivate mutating func migrateDoorbellEntity() -> Bool {
        let oldID = "camera.dalg_doorbell_high"
        let newID = "camera.doorbell_high"
        var changed = false
        if defaultCameraID == oldID {
            defaultCameraID = newID
            changed = true
        }
        for index in cameraAssociations.indices where cameraAssociations[index].cameraEntityID == oldID {
            cameraAssociations[index].cameraEntityID = newID
            changed = true
        }
        return changed
    }

    private enum CodingKeys: String, CodingKey {
        case showsLights, showsOpenings, showsAlarm, showsCameras, showsWeather
        case showsIndoorClimate, showsEnergy, lightsGroupID, doorsGroupID, windowsGroupID
        case artworkMediaPlayerEntityID, mediaPlayerEntityID, alarmEntityID, weatherEntityID, outdoorTemperatureEntityID, indoorTemperatureEntityID
        case humidityEntityID, currentPowerEntityID, todayEnergyEntityID, showsAdditionalOpenings
        case additionalOpeningIDs, cameraAssociations, defaultCameraID
        case includedLightIDs, excludedLightIDs, includedDoorIDs, includedWindowIDs
        case automaticallyFocusesDetectedCamera, detectionHighlightSeconds, contextualAnimations
    }

    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        showsLights = try values.decodeIfPresent(Bool.self, forKey: .showsLights) ?? showsLights
        showsOpenings = try values.decodeIfPresent(Bool.self, forKey: .showsOpenings) ?? showsOpenings
        showsAlarm = try values.decodeIfPresent(Bool.self, forKey: .showsAlarm) ?? showsAlarm
        showsCameras = try values.decodeIfPresent(Bool.self, forKey: .showsCameras) ?? showsCameras
        showsWeather = try values.decodeIfPresent(Bool.self, forKey: .showsWeather) ?? showsWeather
        showsIndoorClimate = try values.decodeIfPresent(Bool.self, forKey: .showsIndoorClimate) ?? showsIndoorClimate
        showsEnergy = try values.decodeIfPresent(Bool.self, forKey: .showsEnergy) ?? showsEnergy
        lightsGroupID = try values.decodeIfPresent(String.self, forKey: .lightsGroupID) ?? lightsGroupID
        doorsGroupID = try values.decodeIfPresent(String.self, forKey: .doorsGroupID) ?? doorsGroupID
        windowsGroupID = try values.decodeIfPresent(String.self, forKey: .windowsGroupID) ?? windowsGroupID
        alarmEntityID = try values.decodeIfPresent(String.self, forKey: .alarmEntityID) ?? alarmEntityID
        mediaPlayerEntityID = try values.decodeIfPresent(String.self, forKey: .mediaPlayerEntityID) ?? mediaPlayerEntityID
        artworkMediaPlayerEntityID = try values.decodeIfPresent(String.self, forKey: .artworkMediaPlayerEntityID) ?? mediaPlayerEntityID
        weatherEntityID = try values.decodeIfPresent(String.self, forKey: .weatherEntityID) ?? weatherEntityID
        outdoorTemperatureEntityID = try values.decodeIfPresent(String.self, forKey: .outdoorTemperatureEntityID) ?? outdoorTemperatureEntityID
        indoorTemperatureEntityID = try values.decodeIfPresent(String.self, forKey: .indoorTemperatureEntityID) ?? indoorTemperatureEntityID
        humidityEntityID = try values.decodeIfPresent(String.self, forKey: .humidityEntityID) ?? humidityEntityID
        currentPowerEntityID = try values.decodeIfPresent(String.self, forKey: .currentPowerEntityID) ?? currentPowerEntityID
        todayEnergyEntityID = try values.decodeIfPresent(String.self, forKey: .todayEnergyEntityID) ?? todayEnergyEntityID
        showsAdditionalOpenings = try values.decodeIfPresent(Bool.self, forKey: .showsAdditionalOpenings) ?? showsAdditionalOpenings
        additionalOpeningIDs = try values.decodeIfPresent([String].self, forKey: .additionalOpeningIDs) ?? additionalOpeningIDs
        includedLightIDs = try values.decodeIfPresent([String].self, forKey: .includedLightIDs) ?? includedLightIDs
        excludedLightIDs = try values.decodeIfPresent([String].self, forKey: .excludedLightIDs) ?? excludedLightIDs
        includedDoorIDs = try values.decodeIfPresent([String].self, forKey: .includedDoorIDs) ?? includedDoorIDs
        includedWindowIDs = try values.decodeIfPresent([String].self, forKey: .includedWindowIDs) ?? includedWindowIDs
        cameraAssociations = try values.decodeIfPresent([HomeCameraAssociation].self, forKey: .cameraAssociations) ?? cameraAssociations
        defaultCameraID = try values.decodeIfPresent(String.self, forKey: .defaultCameraID) ?? defaultCameraID
        automaticallyFocusesDetectedCamera = try values.decodeIfPresent(Bool.self, forKey: .automaticallyFocusesDetectedCamera) ?? automaticallyFocusesDetectedCamera
        detectionHighlightSeconds = try values.decodeIfPresent(Int.self, forKey: .detectionHighlightSeconds) ?? detectionHighlightSeconds
        contextualAnimations = try values.decodeIfPresent(Bool.self, forKey: .contextualAnimations) ?? contextualAnimations
        if !Self.allowedDetectionDurations.contains(detectionHighlightSeconds) { detectionHighlightSeconds = 30 }
    }
}

@MainActor
@Observable
final class HomeOverviewPreferencesStore {
    nonisolated static let storageKey = "homeOverview.preferences.v1"
    private let defaults: UserDefaults
    var preferences: HomeOverviewPreferences { didSet { persist() } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           var decoded = try? JSONDecoder().decode(HomeOverviewPreferences.self, from: data) {
            let migrated = decoded.migrateDoorbellEntity()
            preferences = decoded
            if migrated { persist() }
        } else {
            preferences = .defaults
        }
    }

    func reset() { preferences = .defaults }

    private func persist() {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
