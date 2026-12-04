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

nonisolated enum HomeLivingSlide: String, CaseIterable, Identifiable, Hashable, Sendable {
    case house, weather, energy, vehicle, calendar, media, camera, openings, problems
    var id: Self { self }
    var title: String {
        switch self { case .house: "Maison"; case .weather: "Météo"; case .energy: "Énergie"; case .vehicle: "Voiture"; case .calendar: "Calendrier"; case .media: "Média"; case .camera: "Caméra"; case .openings: "Portail / Garage"; case .problems: "Problèmes" }
    }
    var visibilityKeyPath: WritableKeyPath<HomeOverviewPreferences, Bool> {
        switch self {
        case .house: \.showsSlideHouse
        case .weather: \.showsSlideWeather
        case .energy: \.showsSlideEnergy
        case .vehicle: \.showsSlideVehicle
        case .calendar: \.showsSlideCalendar
        case .media: \.showsSlideMedia
        case .camera: \.showsSlideCamera
        case .openings: \.showsSlideOpenings
        case .problems: \.showsSlideProblems
        }
    }
}

nonisolated struct OutletPowerAssociation: Codable, Equatable, Sendable {
    let sensorID: String
    let isAutomatic: Bool

    static func wattsPerUnit(of entity: HAEntity) -> Double? {
        guard entity.domain == "sensor" else { return nil }
        if let deviceClass = entity.attributes["device_class"]?.stringValue, deviceClass != "power" {
            return nil
        }
        switch entity.unitOfMeasurement {
        case "µW", "μW": return 0.000001
        case "mW": return 0.001
        case "W": return 1
        case "kW": return 1_000
        case "MW": return 1_000_000
        case "GW": return 1_000_000_000
        case "TW": return 1_000_000_000_000
        default: return nil
        }
    }

    static func watts(from entity: HAEntity) -> Double? {
        guard entity.availability == .available, let scale = wattsPerUnit(of: entity),
              let value = Double(entity.state) else { return nil }
        let watts = value * scale
        return watts.isFinite ? watts : nil
    }
}

nonisolated struct HomeOverviewPreferences: Codable, Equatable, Sendable {
    // String identifiers allow unknown/new slides without losing older preferences.
    var slideOrder: [String] = HomeLivingSlide.allCases.map(\.rawValue)
    var orderedSlides: [HomeLivingSlide] {
        var seen = Set<HomeLivingSlide>()
        return (slideOrder.compactMap(HomeLivingSlide.init(rawValue:)) + HomeLivingSlide.allCases)
            .filter { seen.insert($0).inserted }
    }

    var automaticallyHidesInactiveSlides = false
    var showsSlideHouse = true
    var showsSlideWeather = true
    var showsSlideEnergy = false
    var showsSlideVehicle = true
    var showsSlideCalendar = true
    var showsSlideMedia = false
    var showsSlideCamera = false
    var showsSlideOpenings = false
    var showsSlideProblems = false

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
    var selectedOutletIDs: [String] = []
    var outletPowerAssociations: [String: OutletPowerAssociation] = [:]

    func outletPowerSensorID(for outletID: String) -> String? {
        guard let id = outletPowerAssociations[outletID]?.sensorID,
              id.hasPrefix("sensor."), HAOperationalEntityScope.isValidEntityID(id) else { return nil }
        return id
    }

    var configuredOutletIDs: [String] {
        var seen = Set<String>()
        return selectedOutletIDs.filter {
            ($0.hasPrefix("switch.") || $0.hasPrefix("fan."))
                && HAOperationalEntityScope.isValidEntityID($0) && seen.insert($0).inserted
        }
    }
    var includedLightIDs: [String] = []
    var excludedLightIDs: [String] = []
    var includedDoorIDs: [String] = []
    var includedWindowIDs: [String] = []

    var cameraAssociations: [HomeCameraAssociation] = Self.defaultCameraAssociations
    var defaultCameraID = "camera.doorbell_high"
    var automaticallyFocusesDetectedCamera = true
    var detectionHighlightSeconds = 15
    var automaticallyAdvancesSlides = true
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
        case slideOrder, automaticallyHidesInactiveSlides
        case showsSlideMedia, showsSlideCamera, showsSlideOpenings, showsSlideProblems
        case showsSlideHouse, showsSlideWeather, showsSlideEnergy, showsSlideVehicle, showsSlideCalendar
        case showsLights, showsOpenings, showsAlarm, showsCameras, showsWeather
        case showsIndoorClimate, showsEnergy, lightsGroupID, doorsGroupID, windowsGroupID
        case artworkMediaPlayerEntityID, mediaPlayerEntityID, alarmEntityID, weatherEntityID, outdoorTemperatureEntityID, indoorTemperatureEntityID
        case humidityEntityID, currentPowerEntityID, todayEnergyEntityID, showsAdditionalOpenings
        case additionalOpeningIDs, cameraAssociations, defaultCameraID
        case selectedOutletIDs, outletPowerAssociations
        case includedLightIDs, excludedLightIDs, includedDoorIDs, includedWindowIDs
        case automaticallyFocusesDetectedCamera, detectionHighlightSeconds, automaticallyAdvancesSlides, contextualAnimations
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
        automaticallyHidesInactiveSlides = try values.decodeIfPresent(Bool.self, forKey: .automaticallyHidesInactiveSlides) ?? false
        slideOrder = try values.decodeIfPresent([String].self, forKey: .slideOrder) ?? slideOrder
        showsSlideHouse = try values.decodeIfPresent(Bool.self, forKey: .showsSlideHouse) ?? true
        showsSlideWeather = try values.decodeIfPresent(Bool.self, forKey: .showsSlideWeather) ?? showsWeather
        showsSlideEnergy = try values.decodeIfPresent(Bool.self, forKey: .showsSlideEnergy) ?? showsEnergy
        showsSlideVehicle = try values.decodeIfPresent(Bool.self, forKey: .showsSlideVehicle) ?? true
        showsSlideCalendar = try values.decodeIfPresent(Bool.self, forKey: .showsSlideCalendar) ?? true
        showsSlideMedia = try values.decodeIfPresent(Bool.self, forKey: .showsSlideMedia) ?? false
        showsSlideCamera = try values.decodeIfPresent(Bool.self, forKey: .showsSlideCamera) ?? false
        showsSlideOpenings = try values.decodeIfPresent(Bool.self, forKey: .showsSlideOpenings) ?? false
        showsSlideProblems = try values.decodeIfPresent(Bool.self, forKey: .showsSlideProblems) ?? false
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
        selectedOutletIDs = try values.decodeIfPresent([String].self, forKey: .selectedOutletIDs) ?? []
        outletPowerAssociations = try values.decodeIfPresent([String: OutletPowerAssociation].self, forKey: .outletPowerAssociations) ?? [:]
        includedLightIDs = try values.decodeIfPresent([String].self, forKey: .includedLightIDs) ?? includedLightIDs
        excludedLightIDs = try values.decodeIfPresent([String].self, forKey: .excludedLightIDs) ?? excludedLightIDs
        includedDoorIDs = try values.decodeIfPresent([String].self, forKey: .includedDoorIDs) ?? includedDoorIDs
        includedWindowIDs = try values.decodeIfPresent([String].self, forKey: .includedWindowIDs) ?? includedWindowIDs
        cameraAssociations = try values.decodeIfPresent([HomeCameraAssociation].self, forKey: .cameraAssociations) ?? cameraAssociations
        defaultCameraID = try values.decodeIfPresent(String.self, forKey: .defaultCameraID) ?? defaultCameraID
        automaticallyFocusesDetectedCamera = try values.decodeIfPresent(Bool.self, forKey: .automaticallyFocusesDetectedCamera) ?? automaticallyFocusesDetectedCamera
        detectionHighlightSeconds = try values.decodeIfPresent(Int.self, forKey: .detectionHighlightSeconds) ?? detectionHighlightSeconds
        automaticallyAdvancesSlides = try values.decodeIfPresent(Bool.self, forKey: .automaticallyAdvancesSlides) ?? automaticallyAdvancesSlides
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

    enum OrderError: LocalizedError {
        case invalid, persistence
        var errorDescription: String? {
            switch self {
            case .invalid: "L’ordre proposé ne contient pas exactement toutes les cartes."
            case .persistence: "L’ordre enregistré ne correspond pas au déplacement. Le nouvel ordre affiché n’a pas été confirmé comme sauvegardé."
            }
        }
    }

    func setSlideOrder(_ slides: [HomeLivingSlide]) throws {
        guard slides.count == HomeLivingSlide.allCases.count,
              Set(slides) == Set(HomeLivingSlide.allCases) else { throw OrderError.invalid }
        var candidate = preferences
        candidate.slideOrder = slides.map(\.rawValue)
            + preferences.slideOrder.filter { HomeLivingSlide(rawValue: $0) == nil }
        guard candidate.orderedSlides == slides else { throw OrderError.invalid }
        let data = try JSONEncoder().encode(candidate)
        // Avoid publishing a candidate that could not even be encoded.
        guard try JSONDecoder().decode(HomeOverviewPreferences.self, from: data).orderedSlides == slides else {
            throw OrderError.invalid
        }
        preferences = candidate // The existing didSet persists once.
        guard let saved = defaults.data(forKey: Self.storageKey),
              try JSONDecoder().decode(HomeOverviewPreferences.self, from: saved).orderedSlides == slides else {
            throw OrderError.persistence
        }
    }

    func resetDisplayPreferences() {
        var copy = preferences
        let defaults = HomeOverviewPreferences.defaults
        let flags: [WritableKeyPath<HomeOverviewPreferences, Bool>] = [
            \.automaticallyHidesInactiveSlides, \.showsSlideHouse, \.showsSlideWeather,
            \.showsSlideEnergy, \.showsSlideVehicle, \.showsSlideCalendar, \.showsSlideMedia,
            \.showsSlideCamera, \.showsSlideOpenings, \.showsSlideProblems, \.showsLights,
            \.showsOpenings, \.showsAlarm, \.showsCameras, \.showsWeather, \.showsIndoorClimate,
            \.showsEnergy, \.showsAdditionalOpenings, \.automaticallyAdvancesSlides, \.contextualAnimations
        ]
        for flag in flags { copy[keyPath: flag] = defaults[keyPath: flag] }
        copy.slideOrder = defaults.slideOrder
        preferences = copy
    }

    func reset() { preferences = .defaults }

    private func persist() {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
