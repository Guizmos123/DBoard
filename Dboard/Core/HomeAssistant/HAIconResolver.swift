import Foundation

nonisolated struct HAIconResolver: Sendable {
    func resolve(
        entity: HAEntity,
        customIcon: DboardIcon? = nil,
        cardIcon: DboardIcon? = nil
    ) -> DboardIcon {
        if entity.availability == .unavailable { return .system("wifi.slash") }
        if let icon = valid(customIcon) { return icon }
        if let icon = valid(cardIcon) { return icon }
        if let deviceClass = entity.attributes["device_class"]?.stringValue,
           let icon = deviceClassIcons[deviceClass] { return icon }
        if let homeAssistantIcon = entity.attributes["icon"]?.stringValue,
           homeAssistantIcon.lowercased().hasPrefix("mdi:"),
           MaterialIconCatalog.contains(homeAssistantIcon) {
            return .material(DboardIcon.normalizeMaterialID(homeAssistantIcon))
        }
        return domainIcons[entity.domain] ?? .fallback
    }

    private func valid(_ icon: DboardIcon?) -> DboardIcon? {
        guard let icon else { return nil }
        switch icon {
        case let .system(name): return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : icon
        case let .material(name): return MaterialIconCatalog.contains(name) ? .material(DboardIcon.normalizeMaterialID(name)) : nil
        }
    }

    private var domainIcons: [String: DboardIcon] {
        [
            "light": DboardIconLibrary.lights, "switch": DboardIconLibrary.outlets,
            "alarm_control_panel": DboardIconLibrary.alarm, "binary_sensor": DboardIconLibrary.security,
            "sensor": DboardIcon.system("sensor.fill"), "climate": DboardIconLibrary.temperature,
            "scene": DboardIcon.system("sparkles"), "script": DboardIcon.system("scroll.fill")
        ]
    }

    private var deviceClassIcons: [String: DboardIcon] {
        [
            "door": DboardIconLibrary.doors, "window": DboardIconLibrary.windows,
            "temperature": DboardIconLibrary.temperature, "humidity": DboardIconLibrary.humidity,
            "power": DboardIconLibrary.energy, "energy": DboardIconLibrary.energy,
            "opening": DboardIcon.system("rectangle.portrait.and.arrow.forward")
        ]
    }
}
