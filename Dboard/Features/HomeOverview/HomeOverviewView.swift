import SwiftUI
import CoreGraphics

struct HomeOverviewView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.sharedCalendarStore) private var calendarStore
    @Environment(\.calendar) private var environmentCalendar
    @Environment(\.timeZone) private var timeZone
    @ScaledMetric(relativeTo: .subheadline) private var headerBubbleHeight = 38
    @State private var panelVisible = false
    @State private var entrance = false
    @State private var store = HomeOverviewStore()
    @State private var cameraPlayback = HomeCameraPlaybackSession()
    @State private var detail: HomeOverviewDetail?
    @State private var isOverviewVisible = false
    @State private var calendarOwner = UUID()
    @State private var calendarDate = Date()
    @Environment(\.dashboardAmbience) private var dashboardAmbience

    private var preferences: HomeOverviewPreferences { container.homeOverviewPreferences.preferences }
    private var lightEntities: [String: HAEntity] { HomeOverviewEntityScope.lights(container.entityStore, preferences) }
    private var openingEntities: [String: HAEntity] { HomeOverviewEntityScope.openings(container.entityStore, preferences) }
    private var cameraEntities: [String: HAEntity] { HomeOverviewEntityScope.cameras(container.entityStore, preferences) }
    private func entity(_ id: String) -> HAEntity? { container.entityStore.entity(id: id) }
    private func measurement(_ id: String, fallbackUnit: String? = nil) -> HomeMeasurement {
        store.measurement(id, entities: container.entityStore.projection(ids: [id]), fallbackUnit: fallbackUnit)
    }
    private var lights: HomeCountSummary { store.countSummary(title: "Lumières", groupID: preferences.lightsGroupID, entities: lightEntities, includedIDs: preferences.includedLightIDs, excludedIDs: preferences.excludedLightIDs) }
    private var openings: HomeCountSummary { store.openings(preferences: preferences, entities: openingEntities) }
    private var alarm: HomeAlarmSummary { store.alarm(entityID: preferences.alarmEntityID, entities: container.entityStore.projection(ids: [preferences.alarmEntityID])) }
    private var allowsMotion: Bool { preferences.contextualAnimations && container.themeManager.allowsMotion(systemReduceMotion: reduceMotion) }

    var body: some View {
        HomeAtmosphericBackground(
            ambientArtwork: dashboardAmbience?.artwork,
            ambientArtworkID: dashboardAmbience?.identity,
            artworkAccent: dashboardAmbience?.accent,
            allowsMotion: allowsMotion
        ) {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    if preferences.showsAlarm { HomeOverviewObservedContent { alarmModule } }
                    Spacer()
                    ActivityButton(usesStandaloneGlass: true, iconContainerSize: 28)
                        .font(.body)
                        .imageScale(.medium)
                        .controlSize(.regular)
                        .frame(width: 44, height: 44)
                    SettingsButton(iconContainerSize: 28)
                        .labelStyle(.iconOnly)
                        .font(.body)
                        .imageScale(.medium)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.regular)
                        .frame(width: 44, height: 44)
                }
                .symbolEffectsRemoved(!livingMotion)
                .livingEntrance(entrance, order: 0, enabled: allowsMotion)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                GeometryReader { viewport in
                    ScrollView {
                        HomeDashboardSurface {
                            HomeDashboardVerticalLayout(minimumHeight: max(0, viewport.size.height - 2 * 12 - 2 * 18)) {
                                HomeOverviewObservedContent {
                                    HomeLivingCarousel(slides: slides, active: livingMotion) { slide in
                                        HomeOverviewObservedContent { carouselSlide(slide) }
                                    }
                                }
                                .livingEntrance(entrance, order: 1, enabled: allowsMotion)
                                HomeOverviewObservedContent { compactIndicators }
                                    .livingEntrance(entrance, order: 2, enabled: allowsMotion)
                                if preferences.showsEnergy && !hasEnergySlide {
                                    HomeInsetSurface { HomeOverviewObservedContent { energyModule } }
                                }
                                if preferences.showsCameras {
                                    HomeOverviewObservedContent { cameraModule }.livingEntrance(entrance, order: 3, enabled: allowsMotion)
                                }
                                AppleTVMiniPlayer(
                                    isActive: isOverviewVisible && scenePhase == .active && detail == nil,
                                    allowsMotion: allowsMotion
                                )
                                .id(preferences.mediaPlayerEntityID)
                            }
                            .symbolEffectsRemoved(!livingMotion)
                        }
                        .onScrollVisibilityChange(threshold: 0.1) { panelVisible = $0 }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .onChange(of: isOverviewVisible, initial: true) { _, visible in
            DBoardPerformance.event("HomeEntranceRequested", value: visible ? 1 : 0)
            entrance = visible
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            DBoardPerformance.event("HomeAppear")
            isOverviewVisible = true
            startCameraTracking()
            refresh()
            updateCalendarActivity()
        }
        .onDisappear {
            DBoardPerformance.event("HomeDisappear")
            isOverviewVisible = false
            updateCalendarActivity()
            if detail != .camera { store.stop() }
        }
        .onChange(of: scenePhase) { _, phase in
            updateCalendarActivity()
            if phase == .active, isOverviewVisible || detail == .camera {
                startCameraTracking()
                refresh()
            } else { store.stop() }
        }
        .onChange(of: detail) { _, value in
            if value == nil { updateCalendarActivity() }
            if !isOverviewVisible && value != .camera { store.stop() }
        }
        .onChange(of: localCalendar) { _, _ in updateCalendarActivity() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            updateCalendarActivity()
        }
        .onChange(of: container.entityStore.syncState) { _, _ in refresh() }
        .onChange(of: container.homeAssistantClient.state) { _, _ in refresh() }
        .background {
            HomeOverviewCameraObservation { refresh() }
        }
        .onChange(of: container.homeOverviewPreferences.preferences) { _, _ in refresh() }
        .sheet(item: $detail, onDismiss: { cameraPlayback.releaseSheet() }) { item in detailSheet(item) }
        .animation(allowsMotion ? AnimationTokens.state : nil, value: lights)
        .animation(allowsMotion ? AnimationTokens.state : nil, value: openings)
        .animation(allowsMotion ? AnimationTokens.state : nil, value: alarm)
        .animation(allowsMotion ? AnimationTokens.state : nil, value: store.focusedCamera)
    }

    private var livingMotion: Bool {
        allowsMotion && isOverviewVisible && panelVisible && scenePhase == .active && detail == nil
    }

    private var sceneAccent: Color {
        switch globalLevel {
        case .critical: .red
        case .attention, .active: .orange
        case .offline, .unknown: .gray
        case .normal: .cyan
        }
    }

    private var vehicle: VehicleSnapshot { VehicleSnapshot(store: container.entityStore) }

    private var hasEnergySlide: Bool {
        entity(preferences.currentPowerEntityID)?.availability == .available
            || entity(preferences.todayEnergyEntityID)?.availability == .available
    }

    private var slides: [HomeLivingSlide] {
        var result: [HomeLivingSlide] = [.house]
        if preferences.showsWeather {
            let outdoor = measurement(preferences.outdoorTemperatureEntityID, fallbackUnit: "°C")
            if outdoor.isAvailable || entity(preferences.weatherEntityID)?.availability == .available { result.append(.weather) }
        }
        if preferences.showsEnergy && hasEnergySlide { result.append(.energy) }
        if vehicle.measurement("batterie") != "—" || vehicle.measurement("autonomie_de_la_batterie") != "—" || vehicle.raw("etat_de_charge") != nil || vehicle.plugged != nil { result.append(.vehicle) }
        result.append(.calendar)
        return result
    }

    private var localCalendar: Calendar {
        var calendar = environmentCalendar
        calendar.timeZone = timeZone
        return calendar
    }

    private func updateCalendarActivity() {
        let active = (isOverviewVisible || detail == .calendar) && scenePhase == .active
        guard active else {
            calendarStore.wrappedValue?.setActive(visible: false, foreground: false, owner: calendarOwner)
            return
        }
        calendarDate = .now
        if calendarStore.wrappedValue == nil {
            calendarStore.wrappedValue = CalendarStore(
                entities: container.entityStore, connection: container.homeAssistantClient, calendarPool: container.calendarPool
            )
        }
        guard let calendar = calendarStore.wrappedValue else { return }
        // The full calendar owns its displayed period while its sheet is open.
        if detail != .calendar {
            try? calendar.select(date: calendarDate, mode: .week, calendar: localCalendar)
        }
        calendar.setActive(visible: true, foreground: true, owner: calendarOwner, diagnosticPage: .home)
    }

    private var calendarSummary: CalendarTodaySummary {
        CalendarTodaySummary(
            store: calendarStore.wrappedValue,
            connected: container.homeAssistantClient.state == .connected,
            synchronized: container.entityStore.syncState == .synchronized,
            calendar: localCalendar,
            date: calendarDate
        )
    }

    @ViewBuilder private func carouselSlide(_ slide: HomeLivingSlide) -> some View {
        switch slide {
        case .house:
            HomeSlideScene(category: "Maison", headline: globalHeadline,
                supporting: openingPresentation.names.isEmpty ? container.homeAssistantClient.state.shortDescription : openingPresentation.names.joined(separator: " · "),
                footnote: houseSlideFootnote + (openingPresentation.names.isEmpty ? "" : "\n" + container.homeAssistantClient.state.shortDescription), symbol: "house.fill", accent: sceneAccent)
        case .weather:
            let temperature = measurement(preferences.outdoorTemperatureEntityID, fallbackUnit: "°C")
            Button { detail = .weather } label: {
                HomeSlideScene(category: "Dehors", headline: measurementText(temperature),
                    supporting: entity(preferences.weatherEntityID).map { weatherLabel($0.state) } ?? "Conditions indisponibles",
                    footnote: "Météo extérieure", symbol: weatherSymbol(entity(preferences.weatherEntityID)?.state), accent: .cyan)
            }.buttonStyle(HomeLivingPressStyle()).accessibilityHint("Afficher la météo")
        case .energy:
            let power = measurement(preferences.currentPowerEntityID)
            let energy = measurement(preferences.todayEnergyEntityID, fallbackUnit: "kWh")
            Button { detail = .solar } label: {
                HomeSlideScene(category: "Énergie", headline: measurementText(power),
                    supporting: measurementText(energy) + " aujourd’hui",
                    footnote: "Puissance instantanée", symbol: "bolt.fill", accent: .orange)
            }.buttonStyle(HomeLivingPressStyle()).accessibilityHint("Afficher la production solaire")
        case .calendar:
            Button { detail = .calendar } label: {
                HomeSlideScene(category: "Calendrier", headline: "", supporting: "", footnote: "",
                    symbol: "calendar", accent: .blue, calendarSummary: calendarSummary)
            }
            .buttonStyle(HomeLivingPressStyle())
            .accessibilityHint("Afficher le calendrier")
        case .vehicle:
            let snapshot = vehicle
            HomeSlideScene(category: "Mégane E-Tech", headline: snapshot.status.label,
                supporting: [snapshot.measurement("batterie") == "—" ? nil : "Batterie " + snapshot.measurement("batterie"), snapshot.measurement("autonomie_de_la_batterie") == "—" ? nil : "Autonomie " + snapshot.measurement("autonomie_de_la_batterie")].compactMap { $0 }.joined(separator: " · "),
                footnote: "Votre véhicule", symbol: "car.side.fill", accent: snapshot.status.color)
        }
    }

    private var openingPresentation: HomeOpeningPresentation {
        HomeOpeningPresentation(summary: openings, preferences: preferences, entities: openingEntities)
    }

    private var houseSlideFootnote: String {
        var parts: [String] = []
        if preferences.showsLights { parts.append(lights.activeCount.map { "\($0) lumière(s) allumée(s)" } ?? lights.fallbackState ?? "Lumières indisponibles") }
        if preferences.showsOpenings { parts.append(openings.activeCount.map { "\($0) ouvrant(s) ouvert(s)" } ?? openings.fallbackState ?? "Ouvrants indisponibles") }
        return parts.joined(separator: " · ")
    }

    private func measurementText(_ measurement: HomeMeasurement) -> String {
        measurement.value + (measurement.unit.map { " \($0)" } ?? "")
    }

    private var compactIndicators: some View {
        HomeIndicatorLayout(columns: dynamicTypeSize.isAccessibilitySize ? 1 : 2) {
            if preferences.showsLights {
                HomeOverviewObservedContent {
                    HomeCountModule(summary: lights, symbol: "lightbulb.fill", glowColor: .orange) { detail = .lights }
                }
            }
            if preferences.showsOpenings {
                HomeOverviewObservedContent {
                    HomeCountModule(summary: openings, symbol: "door.left.hand.open", glowColor: .red, activeAccent: .red) { detail = .openings }
                }
            }
            if preferences.showsWeather {
                HomeOverviewObservedContent {
                    let temperature = measurement(preferences.outdoorTemperatureEntityID, fallbackUnit: "°C")
                    Group {
                        Button { detail = .weather } label: {
                            HomeDashboardReading(title: "Extérieur", value: roundedTemperature(temperature), unit: temperature.unit,
                                secondary: entity(preferences.weatherEntityID).map { weatherLabel($0.state) } ?? "Source introuvable",
                                symbol: weatherSymbol(entity(preferences.weatherEntityID)?.state), accent: .primary)
                        }.buttonStyle(HomeDashboardCardStyle()).accessibilityElement(children: .combine)
                            .accessibilityHint("Afficher la météo")
                    }
                    .animation(allowsMotion ? AnimationTokens.state : nil, value: temperature.value)
                }
            }
            if preferences.showsIndoorClimate {
                HomeOverviewObservedContent {
                    let temperature = measurement(preferences.indoorTemperatureEntityID, fallbackUnit: "°C")
                    let humidity = measurement(preferences.humidityEntityID, fallbackUnit: "%")
                    Group {
                        Button { detail = .climate } label: {
                            HomeDashboardReading(title: "Intérieur", value: roundedTemperature(temperature), unit: temperature.unit,
                                secondary: "Humidité " + measurementText(humidity), symbol: "thermometer.medium", accent: .primary)
                        }.buttonStyle(HomeDashboardCardStyle()).accessibilityElement(children: .combine)
                            .accessibilityHint("Afficher le climat intérieur")
                    }
                    .animation(allowsMotion ? AnimationTokens.state : nil, value: temperature.value)
                    .animation(allowsMotion ? AnimationTokens.state : nil, value: humidity.value)
                }
            }
        }
    }

    /// Formatting is confined to the two temperature tiles; sensor precision stays intact.
    private func roundedTemperature(_ measurement: HomeMeasurement) -> String {
        guard measurement.isAvailable,
              let value = Double(measurement.value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")),
              value.isFinite else { return measurement.value }
        return value.rounded().formatted(.number.precision(.fractionLength(0)))
    }

    private var alarmModule: some View {
        Button { detail = .alarm } label: {
            Image(systemName: "shield.fill")
                .font(.title3.weight(.medium)).foregroundStyle(alarmShieldColor)
                .symbolEffect(.bounce, value: alarm.state)
                .frame(width: max(44, headerBubbleHeight), height: max(44, headerBubbleHeight))
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(HomeLivingPressStyle())
        .accessibilityLabel("Sécurité : " + alarm.label)
        .accessibilityHint("Afficher le détail de l’alarme")
    }

    private var alarmShieldColor: Color {
        switch alarm.state {
        case "armed_home", "armed_away", "armed_night", "armed_vacation", "armed_custom_bypass": .green
        case "disarmed", "triggered": .red
        default: .gray
        }
    }

    private var cameraModule: some View {
        Button {
            if store.focusedCamera.cameraExists {
                cameraPlayback.sheetPresented = true
                detail = .camera
            }
        } label: {
            Group {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Caméras", systemImage: "video.fill").font(.headline)
                        Spacer()
                        if store.focusedCamera.isDetection {
                            Label("Détection", systemImage: "wave.3.right.circle.fill")
                                .font(.caption.bold()).foregroundStyle(levelColor(.attention))
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    if store.focusedCamera.cameraExists {
                        HomeHLSCameraView(
                            entityID: store.focusedCamera.association?.cameraEntityID,
                            isActive: isOverviewVisible && detail == nil,
                            playback: cameraPlayback
                        )
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    } else {
                        HStack(spacing: 10) {
                            Image(systemName: "video.slash.fill").font(.title3).foregroundStyle(.secondary)
                            Text(cameraFallback).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4)
                    }
                    HStack {
                        Text(store.focusedCamera.association?.name ?? "Aucune caméra configurée").font(.subheadline.weight(.semibold))
                        Spacer()
                        if let date = store.focusedCamera.detectedAt {
                            Text(date, style: .time).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.buttonStyle(.plain).disabled(!store.focusedCamera.cameraExists)
    }

    private var energyModule: some View {
        let power = measurement(preferences.currentPowerEntityID)
        let energy = measurement(preferences.todayEnergyEntityID, fallbackUnit: "kWh")
        return Button { detail = .solar } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill").foregroundStyle(.orange)
                        .symbolEffect(.bounce, value: livingMotion ? power.value : "")
                    Text("Énergie").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }.font(.caption.weight(.medium))
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 18) {
                        energyPower(power.value, unit: power.unit)
                        Spacer(minLength: 0)
                        energyToday(energy.value, unit: energy.unit)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        energyPower(power.value, unit: power.unit)
                        energyToday(energy.value, unit: energy.unit)
                    }
                }
            }
            .padding(.top, 14)
            .overlay(alignment: .top) {
                Rectangle().fill(LinearGradient(colors: [.orange.opacity(0.6), .orange.opacity(0.04)], startPoint: .leading, endPoint: .trailing)).frame(height: 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(HomeLivingPressStyle()).accessibilityElement(children: .combine)
        .accessibilityHint("Afficher la production solaire")
        .animation(allowsMotion ? AnimationTokens.state : nil, value: power.value)
        .animation(allowsMotion ? AnimationTokens.state : nil, value: energy.value)
    }

    private func energyPower(_ value: String, unit: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value).font(.system(.title, design: .rounded, weight: .medium)).monospacedDigit().contentTransition(.numericText())
            if let unit { Text(unit).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func energyToday(_ value: String, unit: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value + (unit.map { " \($0)" } ?? "")).font(.subheadline.weight(.medium)).monospacedDigit().contentTransition(.numericText())
            Text("aujourd’hui").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var cameraStatesSynchronized: Bool {
        container.homeAssistantClient.state == .connected && container.entityStore.syncState == .synchronized
    }

    private func startCameraTracking() {
        let appContainer = container
        store.startCameraTracking {
            (
                entities: HomeOverviewEntityScope.cameras(appContainer.entityStore, appContainer.homeOverviewPreferences.preferences),
                preferences: appContainer.homeOverviewPreferences.preferences,
                synchronized: appContainer.homeAssistantClient.state == .connected
                    && appContainer.entityStore.syncState == .synchronized
            )
        }
    }

    private func refresh() {
        guard scenePhase == .active, isOverviewVisible || detail == .camera else { return }
        store.refresh(entities: cameraEntities, preferences: preferences, isSynchronized: cameraStatesSynchronized)
    }

    private var globalLevel: HomeOverviewLevel {
        if container.homeAssistantClient.state != .connected { return .offline }
        if alarm.level == .critical { return .critical }
        if openings.activeCount ?? 0 > 0 { return .attention }
        if alarm.level == .unknown || openings.unknownCount > 0 { return .unknown }
        if store.focusedCamera.isDetection || (lights.activeCount ?? 0) > 0 { return .active }
        return .normal
    }
    private var globalHeadline: String {
        if container.homeAssistantClient.state != .connected { return "Home Assistant hors ligne" }
        if alarm.level == .critical { return "Alarme déclenchée" }
        if let count = openings.activeCount, count > 0 { return openingPresentation.headline }
        if store.focusedCamera.isDetection { return "Activité détectée" }
        if let count = lights.activeCount, count > 0 { return "Maison active" }
        if alarm.level == .unknown || openings.unknownCount > 0 { return "Vérification nécessaire" }
        return "Tout est calme"
    }
    private var cameraFallback: String { store.focusedCamera.cameraExists ? "Aperçu authentifié non disponible" : "Source caméra introuvable" }

    @ViewBuilder private func detailSheet(_ item: HomeOverviewDetail) -> some View {
        switch item {
        case .lights: HomeLightsDetailView(entities: lights.entities)
        case .openings: HomeOpeningsDetailView(entities: openings.entities)
        case .alarm: HomeAlarmDetailView(entityID: preferences.alarmEntityID)
        case .camera: HomeCameraDetailView(store: store, playback: cameraPlayback)
        case .solar: SolarOverviewView()
        case .weather: WeatherOverviewView()
        case .climate: IndoorTemperatureOverviewView()
        case .calendar:
            DboardSheetContainer(title: "Calendrier") {
                AppBackground {
                    ScrollView {
                        CalendarCard()
                            .padding(16)
                    }
                }
            }
            .presentationDetents([.large])
        }
    }
}

/// Camera inputs do not participate in the dashboard's layout observation.
private struct HomeOverviewCameraObservation: View {
    @Environment(AppContainer.self) private var container
    let refresh: () -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: HomeOverviewEntityScope.cameras(
                container.entityStore, container.homeOverviewPreferences.preferences
            )) { _, _ in refresh() }
    }
}

/// The closure executes in this body, so Observation attributes its entity reads to
/// the component rather than to the parent constructing the dashboard layout.
private struct HomeOverviewObservedContent<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

/// Presentation only: consumes the existing monitored opening statuses without adding detection.
@MainActor
struct HomeOpeningPresentation {
    let headline: String
    let names: [String]

    init(summary: HomeCountSummary, preferences: HomeOverviewPreferences, entities: [String: HAEntity]) {
        let opened = summary.entities.filter { $0.availability == .available && ["on", "open", "opening"].contains($0.state) }
        names = opened.map(\.name)
        func members(_ groupID: String, included: [String]) -> Set<String> {
            Set(included + [groupID] + (entities[groupID]?.attributes["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? []))
        }
        let doorIDs = members(preferences.doorsGroupID, included: preferences.includedDoorIDs)
        let windowIDs = members(preferences.windowsGroupID, included: preferences.includedWindowIDs)
        let kinds = opened.map { item -> String in
            switch entities[item.id]?.attributes["device_class"]?.stringValue {
            case "door", "garage_door": return "door"
            case "window": return "window"
            default:
                if doorIDs.contains(item.id) && !windowIDs.contains(item.id) { return "door" }
                if windowIDs.contains(item.id) && !doorIDs.contains(item.id) { return "window" }
                return "unknown"
            }
        }
        if !kinds.isEmpty && kinds.allSatisfy({ $0 == "door" }) {
            headline = kinds.count == 1 ? "Porte ouverte" : "Portes ouvertes"
        } else if !kinds.isEmpty && kinds.allSatisfy({ $0 == "window" }) {
            headline = kinds.count == 1 ? "Fenêtre ouverte" : "Fenêtres ouvertes"
        } else {
            headline = kinds.count > 1 ? "Plusieurs ouvrants ouverts" : "Ouvrant ouvert"
        }
    }
}

private enum HomeOverviewDetail: String, Identifiable { case lights, openings, alarm, camera, weather, climate, solar, calendar; var id: String { rawValue } }

struct HomeAtmosphericBackground<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let ambientArtwork: HACameraSnapshot?
    let ambientArtworkID: String?
    var artworkAccent: HomeAppleTVArtworkAccent? = nil
    let allowsMotion: Bool
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            baseColor.ignoresSafeArea()
            if !reduceTransparency {
                GeometryReader { proxy in
                    Ellipse()
                        .fill(RadialGradient(colors: [cyan.opacity(colorScheme == .dark ? 0.20 : 0.13), .clear], center: .center, startRadius: 0, endRadius: 220))
                        .frame(width: proxy.size.width * 1.15, height: 420)
                        .offset(x: -proxy.size.width * 0.32, y: -150)
                    Ellipse()
                        .fill(RadialGradient(colors: [indigo.opacity(colorScheme == .dark ? 0.16 : 0.07), .clear], center: .center, startRadius: 0, endRadius: 250))
                        .frame(width: proxy.size.width, height: 500)
                        .offset(x: proxy.size.width * 0.42, y: proxy.size.height * 0.20)
                    Ellipse()
                        .fill(RadialGradient(colors: [blue.opacity(colorScheme == .dark ? 0.13 : 0.08), .clear], center: .center, startRadius: 0, endRadius: 240))
                        .frame(width: proxy.size.width * 1.2, height: 480)
                        .offset(x: -proxy.size.width * 0.15, y: proxy.size.height * 0.62)
                }
                .ignoresSafeArea().allowsHitTesting(false)
            }
            if !reduceTransparency, let ambientArtwork {
                HomeArtworkAmbience(artwork: ambientArtwork, accent: artworkAccent, usesFullArtwork: true)
                    .id(ambientArtworkID)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            content
        }
        .animation(allowsMotion ? .easeInOut(duration: 0.6) : nil, value: ambientArtworkID)
    }

    private var baseColor: Color { colorScheme == .dark ? Color(red: 0.025, green: 0.045, blue: 0.085) : Color(red: 0.965, green: 0.985, blue: 1) }
    private var cyan: Color { Color(red: 0.12, green: 0.76, blue: 0.94) }
    private var blue: Color { Color(red: 0.14, green: 0.42, blue: 0.94) }
    private var indigo: Color { Color(red: 0.38, green: 0.28, blue: 0.82) }
}

struct HomeArtworkAmbience: View {
    @Environment(\.colorScheme) private var colorScheme
    let artwork: HACameraSnapshot
    let accent: HomeAppleTVArtworkAccent?
    var usesFullArtwork = false

    var body: some View {
        let accent = accent?.color ?? Color.accentColor
        let counterAccent = self.accent?.counterColor ?? Color.indigo
        return GeometryReader { geometry in
            ZStack {
                artworkImage(in: geometry.size)
                    .blur(radius: 60, opaque: true)
                    .saturation(colorScheme == .dark ? 1.9 : 1.65)
                if !usesFullArtwork {
                    LinearGradient(
                        colors: [accent.opacity(0.18), counterAccent.opacity(0.22), accent.opacity(0.18)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                }
                // Only a light theme-specific veil protects foreground contrast.
                (colorScheme == .dark ? Color.black : Color.white)
                    .opacity(colorScheme == .dark ? 0.28 : 0.22)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }

    @ViewBuilder private func artworkImage(in size: CGSize) -> some View {
        if usesFullArtwork {
            // Map the entire poster to the backdrop before blurring. Aspect distortion
            // is invisible here and preserves every region's relative color coverage.
            Image(artwork.image, scale: 1, label: Text("Ambiance de la pochette"))
                .resizable()
                .frame(width: size.width, height: size.height)
        } else {
            Image(artwork.image, scale: 1, label: Text("Ambiance de la pochette"))
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .scaleEffect(1.5)
        }
    }

}

/// Measures natural block heights first; only spare space expands the indicators and gaps.
private struct HomeDashboardVerticalLayout: Layout {
    let minimumHeight: CGFloat

    private func heights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
    }

    private func gap(_ index: Int) -> CGFloat { index == 0 ? 4 : 18 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let signpost = DBoardPerformance.begin("HomeLayoutMeasure")
        defer { DBoardPerformance.end("HomeLayoutMeasure", signpost) }
        let width = proposal.width ?? 0
        let natural = heights(width: width, subviews: subviews).reduce(0, +)
            + (0..<max(0, subviews.count - 1)).reduce(CGFloat.zero) { $0 + gap($1) }
        return CGSize(width: width, height: max(minimumHeight, natural))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let signpost = DBoardPerformance.begin("HomeLayoutPlace")
        defer { DBoardPerformance.end("HomeLayoutPlace", signpost) }
        var sizes = heights(width: bounds.width, subviews: subviews)
        let gapCount = max(0, subviews.count - 1)
        let baseGaps = (0..<gapCount).reduce(CGFloat.zero) { $0 + gap($1) }
        let surplus = max(0, bounds.height - sizes.reduce(0, +) - baseGaps)
        if sizes.count > 1 {
            sizes[1] = subviews[1].sizeThatFits(.init(width: bounds.width, height: sizes[1] + min(48, surplus * 0.4))).height
        }
        let flexibleGap = gapCount > 0 ? max(0, bounds.height - sizes.reduce(0, +) - baseGaps) / CGFloat(gapCount) : 0
        var y = bounds.minY
        for index in subviews.indices {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                proposal: .init(width: bounds.width, height: sizes[index]))
            y += sizes[index]
            if index < gapCount { y += gap(index) + flexibleGap }
        }
    }
}

/// Same two-column grid (one at accessibility sizes), with at most 24 pt extra per row.
private struct HomeIndicatorLayout: Layout {
    let columns: Int
    private let spacing: CGFloat = 10

    private func rowHeights(width: CGFloat, proposedHeight: CGFloat?, subviews: Subviews) -> [CGFloat] {
        let cellWidth = max(0, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
        let rows = (subviews.count + columns - 1) / columns
        guard rows > 0 else { return [] }
        var heights = Array(repeating: CGFloat.zero, count: rows)
        for index in subviews.indices {
            heights[index / columns] = max(heights[index / columns],
                subviews[index].sizeThatFits(.init(width: cellWidth, height: nil)).height)
        }
        let natural = heights.reduce(0, +) + CGFloat(rows - 1) * spacing
        let growth = min(24, max(0, (proposedHeight ?? natural) - natural) / CGFloat(rows))
        return heights.map { $0 + growth }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let signpost = DBoardPerformance.begin("HomeLayoutMeasure")
        defer { DBoardPerformance.end("HomeLayoutMeasure", signpost) }
        let width = proposal.width ?? 0
        let heights = rowHeights(width: width, proposedHeight: proposal.height, subviews: subviews)
        return CGSize(width: width, height: heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let signpost = DBoardPerformance.begin("HomeLayoutPlace")
        defer { DBoardPerformance.end("HomeLayoutPlace", signpost) }
        let heights = rowHeights(width: bounds.width, proposedHeight: bounds.height, subviews: subviews)
        let cellWidth = max(0, (bounds.width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
        var y = bounds.minY
        for row in heights.indices {
            for column in 0..<columns {
                let index = row * columns + column
                guard index < subviews.count else { break }
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (cellWidth + spacing), y: y),
                    anchor: .topLeading, proposal: .init(width: cellWidth, height: heights[row]))
            }
            y += heights[row] + spacing
        }
    }
}

/// One native glass surface; the Apple TV ambient backdrop stays behind the dashboard UI.
/// Native glass retains the global background's natural material rendering.
private struct HomeDashboardSurface<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder let content: Content

    var body: some View {
        let dashboard = content.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        if reduceTransparency {
            dashboard.background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 28))
        } else {
            dashboard.glassEffect(.regular, in: .rect(cornerRadius: 28))
        }
    }
}

/// A 32 x 32 sample of the artwork determines a restrained accent and opposite accent.
/// This is the same bucket-based color sampling approach as XTubee's Feedarr sheet.
struct HomeAppleTVArtworkAccent: Equatable, Sendable {
    let hue: Double
    let saturation: Double
    let brightness: Double

    var color: Color {
        Color(hue: hue, saturation: saturation, brightness: brightness)
    }

    var counterColor: Color {
        Color(hue: (hue + 0.48).truncatingRemainder(dividingBy: 1),
              saturation: min(0.74, saturation + 0.08),
              brightness: min(0.66, brightness + 0.04))
    }

    nonisolated static func extract(from image: CGImage) -> Self? {
        let sampleWidth = 32
        let sampleHeight = 32
        var pixels = [UInt8](repeating: 0, count: sampleWidth * sampleHeight * 4)
        guard let context = CGContext(
            data: &pixels,
            width: sampleWidth,
            height: sampleHeight,
            bitsPerComponent: 8,
            bytesPerRow: sampleWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight))

        var buckets = [Bucket](repeating: Bucket(), count: 24 * 4 * 4)
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[offset + 3]) / 255
            guard alpha > 0.5 else { continue }
            let red = Double(pixels[offset]) / 255
            let green = Double(pixels[offset + 1]) / 255
            let blue = Double(pixels[offset + 2]) / 255
            let hsb = hsb(red: red, green: green, blue: blue)
            guard hsb.saturation >= 0.16, hsb.brightness >= 0.12, hsb.brightness <= 0.94 else { continue }

            let hueIndex = min(23, Int(hsb.hue * 24))
            let saturationIndex = min(3, Int(hsb.saturation * 4))
            let brightnessIndex = min(3, Int(hsb.brightness * 4))
            let index = hueIndex * 16 + saturationIndex * 4 + brightnessIndex
            let luminancePreference = 1 - abs(hsb.brightness - 0.58) * 0.65
            let weight = (0.35 + hsb.saturation) * luminancePreference * alpha
            buckets[index].weight += weight
            buckets[index].red += red * weight
            buckets[index].green += green * weight
            buckets[index].blue += blue * weight
        }

        guard let bucket = buckets.max(by: { $0.weight < $1.weight }), bucket.weight > 0 else { return nil }
        let selected = hsb(red: bucket.red / bucket.weight,
                           green: bucket.green / bucket.weight,
                           blue: bucket.blue / bucket.weight)
        return Self(hue: selected.hue,
                    saturation: min(0.72, max(0.44, selected.saturation)),
                    brightness: min(0.68, max(0.48, selected.brightness)))
    }

    private nonisolated static func hsb(red: Double, green: Double, blue: Double) -> HSB {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        let saturation = maximum == 0 ? 0 : delta / maximum
        guard delta > 0 else { return HSB(hue: 0, saturation: saturation, brightness: maximum) }
        let rawHue: Double
        if maximum == red { rawHue = (green - blue) / delta }
        else if maximum == green { rawHue = 2 + (blue - red) / delta }
        else { rawHue = 4 + (red - green) / delta }
        let hue = (rawHue / 6).truncatingRemainder(dividingBy: 1)
        return HSB(hue: hue < 0 ? hue + 1 : hue, saturation: saturation, brightness: maximum)
    }

    private struct Bucket {
        var weight = 0.0
        var red = 0.0
        var green = 0.0
        var blue = 0.0
    }

    private struct HSB {
        let hue: Double
        let saturation: Double
        let brightness: Double
    }
}

struct HomeSendableCGImage: @unchecked Sendable {
    let value: CGImage
}

private extension HomeCountSummary {
    var homeIndicatorColor: Color {
        if let activeCount = activeCount, activeCount > 0 { return .orange }
        if unknownCount > 0 {
            return (inactiveCount ?? 0) > 0 ? .orange : .gray
        }
        switch level {
        case .normal: return .green
        case .active, .attention: return .orange
        case .critical: return .red
        case .unknown, .offline: return .gray
        }
    }
}

private struct HomeCountModule: View {
    @Environment(\.colorScheme) private var colorScheme
    let summary: HomeCountSummary
    let symbol: String
    let glowColor: Color
    var activeAccent: Color? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HomeDashboardReading(
                title: summary.title,
                value: summary.activeCount.map { $0.formatted() } ?? "—", unit: nil,
                secondary: summaryText, symbol: symbol,
                accent: (summary.activeCount ?? 0) > 0 ? (activeAccent ?? summary.homeIndicatorColor) : summary.homeIndicatorColor
            )
        }
        .buttonStyle(HomeDashboardCardStyle())
        .shadow(
            color: (summary.activeCount ?? 0) > 0
                ? glowColor.opacity(colorScheme == .dark ? 0.70 : 0.60) : .clear,
            radius: 7, x: 0, y: 0
        )
        .accessibilityElement(children: .combine)
        .accessibilityHint("Afficher le détail des \(summary.title.lowercased())")
    }

    private var summaryText: String {
        let state: String
        if let count = summary.activeCount {
            state = summary.title == "Lumières" ? (count == 0 ? "Éteintes" : "Allumées") : (count == 0 ? "Fermés" : "Ouverts")
        } else {
            state = summary.fallbackState ?? "État inconnu"
        }
        return summary.unknownCount > 0 ? "\(state) · \(summary.unknownCount) indisponible(s)" : state
    }
}

/// Shared type scale and alignment across the three indicators and two temperatures.
private struct HomeDashboardReading: View {
    let title: String
    let value: String
    let unit: String?
    let secondary: String
    let symbol: String?
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let symbol {
                    Image(systemName: symbol).font(.caption)
                        .symbolEffect(.bounce, value: value).accessibilityHidden(true)
                }
                Text(title).font(.subheadline)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 2) { readingValue; readingUnit }
                VStack(alignment: .leading, spacing: 0) { readingValue; readingUnit }
            }
            Text(secondary).font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
        .contentShape(.rect)
    }

    private var readingValue: some View {
        HomeRollingNumber(text: value)
            .font(.title2.weight(.semibold)).foregroundStyle(accent)
    }

    @ViewBuilder private var readingUnit: some View {
        if let unit { Text(unit).font(.caption).foregroundStyle(.secondary) }
    }
}

/// Applies the physical response to the whole glass surface, including its padding.
private struct HomeDashboardCardStyle: ButtonStyle {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Bool {
        container.homeOverviewPreferences.preferences.contextualAnimations && container.themeManager.allowsMotion(systemReduceMotion: reduceMotion)
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(13)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(.rect(cornerRadius: 18))
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
            .scaleEffect(motion && configuration.isPressed ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(motion ? (configuration.isPressed ? .easeOut(duration: 0.1) : .spring(response: 0.38, dampingFraction: 0.78)) : nil, value: configuration.isPressed)
            .sensoryFeedback(.selection, trigger: configuration.isPressed) { _, pressed in pressed }
    }
}

/// Native per-digit vertical rolling; updates retarget SwiftUI's current presentation.
/// No intermediate sensor values, scheduled steps, or appearance-triggered animations.
private struct HomeRollingNumber: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reservedCharacters = 3
    let text: String

    private var number: Double? {
        guard let value = try? FloatingPointFormatStyle<Double>.number.parseStrategy.parse(text), value.isFinite else { return nil }
        return value
    }

    private var motion: Bool {
        number != nil && container.homeOverviewPreferences.preferences.contextualAnimations && container.themeManager.allowsMotion(systemReduceMotion: reduceMotion)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            // Retain the widest digit capacity seen during this view's lifetime.
            Text(String(repeating: "0", count: max(reservedCharacters, number == nil ? 0 : text.count)))
                .hidden().accessibilityHidden(true)
            Text(text)
                .contentTransition(motion ? .numericText(value: number ?? 0) : .identity)
                .animation(motion ? .easeOut(duration: 0.65) : nil, value: number)
        }
        .monospacedDigit()
        .fixedSize(horizontal: true, vertical: false)
        .onChange(of: text, initial: true) { _, current in
            if number != nil { reservedCharacters = max(reservedCharacters, current.count) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

private struct HomeLivingPressStyle: ButtonStyle {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Bool { !reduceMotion && container.homeOverviewPreferences.preferences.contextualAnimations && container.themeManager.allowsMotion(systemReduceMotion: reduceMotion) }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed && motion ? 0.98 : 1, anchor: .center)
            .animation(motion ? .easeOut(duration: 0.16) : nil, value: configuration.isPressed)
    }
}

private struct HomeLivingEntrance: ViewModifier {
    let visible: Bool
    let order: Int
    let enabled: Bool

    func body(content: Content) -> some View {
        content
            .opacity(!enabled || visible ? 1 : 0)
            .offset(y: !enabled || visible ? 0 : 12)
            .animation(enabled && visible ? .spring(response: 0.6, dampingFraction: 0.86).delay(Double(order) * 0.06) : nil, value: visible)
    }
}

private extension View {
    func livingEntrance(_ visible: Bool, order: Int, enabled: Bool) -> some View {
        modifier(HomeLivingEntrance(visible: visible, order: order, enabled: enabled))
    }
}

private enum HomeLivingSlide: String, Identifiable, Hashable {
    case house, weather, energy, vehicle, calendar
    var id: Self { self }
    var title: String {
        switch self { case .house: "Maison"; case .weather: "Météo"; case .energy: "Énergie"; case .vehicle: "Voiture"; case .calendar: "Calendrier" }
    }
}

private extension EnvironmentValues {
    @Entry var homeSlideHeight: CGFloat? = nil
}

/// Intrinsic content is measured before expansion so shorter updates can shrink the carousel.
private struct HomeSlideIntrinsicHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct HomeSlideScene: View {
    @Environment(\.homeSlideHeight) private var sharedHeight
    @Environment(AppContainer.self) private var container
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .largeTitle) private var symbolSize = 42
    let category: String
    let headline: String
    let supporting: String
    let footnote: String
    let symbol: String
    let accent: Color
    var calendarSummary: CalendarTodaySummary? = nil
    @Environment(\.calendar) private var environmentCalendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale

    private var motion: Bool {
        container.homeOverviewPreferences.preferences.contextualAnimations && container.themeManager.allowsMotion(systemReduceMotion: reduceMotion)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Text(category).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: symbol).font(.system(size: symbolSize, weight: .light))
                    .symbolRenderingMode(.hierarchical).foregroundStyle(accent)
                    .symbolEffect(.bounce, value: symbol)
                    .accessibilityHidden(true)
            }
            if let calendarSummary {
                calendarPreview(calendarSummary)
            } else {
                Text(headline).font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .monospacedDigit().contentTransition(.numericText())
                    .fixedSize(horizontal: false, vertical: true)
                Text(supporting).font(.subheadline.weight(.medium))
                    .contentTransition(.numericText()).fixedSize(horizontal: false, vertical: true)
                if !footnote.isEmpty {
                    Text(footnote).font(.caption).foregroundStyle(.secondary)
                        .contentTransition(.numericText()).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(18)
        .fixedSize(horizontal: false, vertical: calendarSummary == nil)
        .background {
            if calendarSummary == nil {
                GeometryReader { proxy in
                    Color.clear.preference(key: HomeSlideIntrinsicHeight.self, value: proxy.size.height)
                }
            }
        }
        .frame(height: calendarSummary == nil ? nil : (sharedHeight ?? 240), alignment: .top)
        .frame(maxWidth: .infinity, minHeight: sharedHeight ?? 0, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 22)
                // Preserve the existing opaque color foundation beneath the glass finish.
                .fill(LinearGradient(
                    colors: [
                        accent.opacity(colorScheme == .dark ? 0.21 : 0.16),
                        accent.opacity(colorScheme == .dark ? 0.18 : 0.14)
                    ],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                ))
                .background(
                    Color.black.opacity(colorScheme == .dark ? 0.22 : 0.09),
                    in: RoundedRectangle(cornerRadius: 22)
                )
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 22)
                )
                .overlay {
                    if !reduceTransparency {
                        Color.clear
                            .glassEffect(.clear, in: .rect(cornerRadius: 22))
                            .overlay {
                                RoundedRectangle(cornerRadius: 22)
                                    .fill(LinearGradient(
                                        colors: [.white.opacity(colorScheme == .dark ? 0.055 : 0.10), .clear, .clear],
                                        startPoint: .topLeading, endPoint: .bottomTrailing
                                    ))
                            }
                    }
                }
                .accessibilityHidden(true)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.28) : Color.black.opacity(0.19),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .animation(motion ? AnimationTokens.state : nil, value: headline)
        .animation(motion ? AnimationTokens.state : nil, value: supporting)
        .animation(motion ? AnimationTokens.state : nil, value: footnote)
    }

    private func calendarPreview(_ summary: CalendarTodaySummary) -> some View {
        var calendar = environmentCalendar
        calendar.timeZone = timeZone
        return VStack(alignment: .leading, spacing: 10) {
            if summary.events.isEmpty {
                Text(summary.isComplete ? "Aucun événement aujourd'hui" : (summary.status ?? "Événements indisponibles"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else {
                ForEach(Array(summary.events.prefix(2))) { event in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(CalendarEventPresentation.eventTime(event, calendar: calendar, locale: locale))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if summary.events.count > 2 {
                    Text("+\(summary.events.count - 2) autres événements")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let status = summary.status {
                    Text(status).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .animation(motion ? AnimationTokens.state : nil, value: summary.events)
    }
}

/// The only automatic cadence is a cancellable six-second presentation task.
/// Its identity excludes sensor values, so live updates never restart the interval.
private struct HomeLivingCarousel<SlideContent: View>: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var initialPageHeight = 240
    let slides: [HomeLivingSlide]
    let active: Bool
    @ViewBuilder let content: (HomeLivingSlide) -> SlideContent
    @State private var carouselVisible = false
    @State private var selection: HomeLivingSlide? = .house
    @State private var heights: [HomeLivingSlide: CGFloat] = [:]
    @State private var manualScrolling = false
    @State private var resumeAt = Date.distantPast

    private struct Playback: Hashable {
        let active: Bool
        let slides: [HomeLivingSlide]
        let manual: Bool
        let resumeAt: Date
    }

    private var playback: Playback {
        Playback(active: active && carouselVisible && !voiceOver && !reduceMotion && !dynamicTypeSize.isAccessibilitySize && slides.count > 1,
                 slides: slides, manual: manualScrolling, resumeAt: resumeAt)
    }

    private var pageHeight: CGFloat {
        slides.compactMap { heights[$0] }.max() ?? initialPageHeight
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal) {
                // Keep each slide at the full carousel width, with a visible gap while swiping.
                HStack(alignment: .top, spacing: 10) {
                    ForEach(slides) { slide in
                        content(slide)
                            .environment(\.homeSlideHeight, pageHeight)
                            .onPreferenceChange(HomeSlideIntrinsicHeight.self) { height in
                                guard height > 0 else { return }
                                if abs((heights[slide] ?? 0) - height) > 0.5 {
                                    DBoardPerformance.event("SlideshowHeightChanged")
                                    heights[slide] = height
                                }
                            }
                            .containerRelativeFrame(.horizontal)
                            .id(slide)
                            .accessibilityHidden(selection != slide)
                    }
                }
                .scrollTargetLayout()
            }
            .frame(height: pageHeight)
            .scrollIndicators(.hidden)
            // View alignment accounts for the inter-card gap; paging would drift after each slide.
            .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
            .scrollPosition(id: $selection)
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting { manualScrolling = true }
                if phase == .idle && manualScrolling {
                    manualScrolling = false
                    resumeAt = .now.addingTimeInterval(12)
                }
            }
            if slides.count > 1 {
                HStack(spacing: 2) {
                    ForEach(slides) { slide in
                        Button {
                            resumeAt = .now.addingTimeInterval(12)
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) { selection = slide }
                        } label: {
                            Capsule().fill(selection == slide ? Color.primary.opacity(0.65) : Color.secondary.opacity(0.22))
                                .frame(width: selection == slide ? 16 : 5, height: 5)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(HomeLivingPressStyle())
                        .accessibilityLabel(slide.title)
                        .accessibilityValue(selection == slide ? "Page actuelle" : "")
                        .accessibilityAddTraits(selection == slide ? [.isSelected] : [])
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: selection)
                // Compact the pagination without shrinking its 44-pt touch targets.
                .padding(.bottom, -10)
            }
        }
        .onScrollVisibilityChange(threshold: 0.5) { carouselVisible = $0 }
        .onChange(of: slides, initial: true) { _, available in
            if selection.map({ available.contains($0) }) != true { selection = available.first }
            heights = heights.filter { available.contains($0.key) }
        }
        .task(id: playback) {
            DBoardPerformance.event("TabHomeCarouselTask")
            DBoardPerformance.tabTask(.home)
            guard playback.active, !playback.manual else { return }
            do {
                while !Task.isCancelled {
                    let delay = max(6, resumeAt.timeIntervalSinceNow)
                    try await Task.sleep(for: .seconds(delay))
                    try Task.checkCancellation()
                    guard let selection, let index = slides.firstIndex(of: selection), slides.count > 1 else { return }
                    withAnimation(.smooth(duration: 0.65)) { self.selection = slides[(index + 1) % slides.count] }
                }
            } catch { /* Visibility, interaction and accessibility changes cancel playback. */ }
        }
    }
}

private struct HomeInsetSurface<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content.padding(13)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

private struct HomeLightsDetailView: View {
    @Environment(AppContainer.self) private var container
    let entities: [HomeEntityStatus]
    @State private var errors: [String: String] = [:]
    private var active: [HomeEntityStatus] { entities.filter { $0.availability == .available && $0.state == "on" } }
    private var unavailable: [HomeEntityStatus] { entities.filter { $0.availability != .available } }
    var body: some View { DboardSheetContainer(title: "Lumières allumées") { List {
        if active.isEmpty { ContentUnavailableView("Toutes les lumières surveillées sont éteintes", systemImage: "lightbulb.slash") }
        else {
            Section("Allumées") { ForEach(active) { lightRow($0) } }
            Section { Button("Tout éteindre", systemImage: "power", role: .destructive) { Task { await turnOffAll() } } }
        }
        if !unavailable.isEmpty { Section("Indisponibles") { ForEach(unavailable) { Label($0.name, systemImage: "exclamationmark.triangle") } } }
    } }.presentationDetents([.medium, .large]) }
    private func lightRow(_ light: HomeEntityStatus) -> some View {
        HStack { Image(systemName: "lightbulb.fill").foregroundStyle(.orange); VStack(alignment: .leading) { Text(light.name); if let brightness = container.entityStore.entity(id: light.id)?.attributes["brightness"]?.intValue { Text("Luminosité \(Int((Double(brightness) / 255 * 100).rounded())) %").font(.caption).foregroundStyle(.secondary) }; if let error = errors[light.id] { Text(error).font(.caption).foregroundStyle(.red) } }; Spacer(); Button("Éteindre") { Task { await turnOff(light) } }.buttonStyle(.bordered).disabled(container.commandClient.isInProgress(entityID: light.id)) }
    }
    private func turnOff(_ light: HomeEntityStatus) async { let result = await container.commandClient.execute(.lightTurnOff(entityID: light.id)); if case let .failed(_, message) = result { errors[light.id] = message } }
    private func turnOffAll() async { for light in active { await turnOff(light) } }
}

private struct HomeOpeningsDetailView: View {
    let entities: [HomeEntityStatus]
    private var opened: [HomeEntityStatus] { entities.filter { $0.availability == .available && ["on", "open", "opening"].contains($0.state) } }
    private var unavailable: [HomeEntityStatus] { entities.filter { $0.availability != .available } }
    var body: some View { DboardSheetContainer(title: "Ouvrants ouverts") { List {
        if opened.isEmpty && unavailable.isEmpty { ContentUnavailableView("Tous les ouvrants surveillés sont fermés", systemImage: "door.left.hand.closed") }
        if !opened.isEmpty { Section("Ouverts") { ForEach(opened) { Label($0.name, systemImage: openingSymbol($0.id)) } } }
        if !unavailable.isEmpty { Section("Inconnus ou indisponibles") { ForEach(unavailable) { opening in VStack(alignment: .leading) { Text(opening.name); Text(opening.id).font(.caption).foregroundStyle(.secondary) } } } }
    } }.presentationDetents([.medium, .large]) }
    private func openingSymbol(_ id: String) -> String { id.localizedCaseInsensitiveContains("window") || id.localizedCaseInsensitiveContains("fenetre") ? "window.vertical.open" : id.localizedCaseInsensitiveContains("garage") ? "door.garage.open" : "door.left.hand.open" }
}
private struct HomeAlarmDetailView: View {
    let entityID: String

    var body: some View {
        DboardSheetContainer(title: "Sécurité") {
            ScrollView {
                AlarmoControlCard(entityID: entityID)
                    .padding(16)
            }
        }
        .presentationDetents([.medium, .large])
    }
}
private struct HomeCameraDetailView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedDetent: PresentationDetent = .medium
    @State private var appeared = false
    @State private var cameraID: String?
    @State private var cameraName: String?
    let store: HomeOverviewStore
    let playback: HomeCameraPlaybackSession
    private var focus: HomeCameraFocus { store.focusedCamera }

    var body: some View {
        DboardSheetContainer(title: cameraName ?? "Caméra") {
            HomeCameraSheetVideo(entityID: cameraID, playback: playback)
                .padding()
        }
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .onAppear {
            if !appeared {
                cameraID = focus.association?.cameraEntityID
                cameraName = focus.association?.name
            }
            playback.sheetPresented = true
            playback.configure(container)
            if scenePhase == .active {
                playback.ensurePlaying(cameraID, retryFailure: !appeared)
            }
            appeared = true
        }
        .onChange(of: container.entityStore.syncState) { _, state in
            if state == .synchronized, scenePhase == .active { playback.ensurePlaying(cameraID) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { playback.ensurePlaying(cameraID) }
            else { playback.stopForBackground() }
        }
        .onDisappear {
            if !playback.fullScreenOwnsRendering { playback.releaseSheet() }
        }
    }
}

struct HomeCameraImageView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.scenePhase) private var scenePhase
    @State private var snapshot: HACameraSnapshot?
    @State private var message: String?
    let entityID: String?
    let isActive: Bool
    var contentMode: ContentMode = .fill
    var showsBackground = true

    private struct Request: Equatable {
        let entityID: String?
        let availability: HAEntityAvailability?
        let active: Bool
        let connected: Bool
        let configuration: HAConnectionConfiguration?
        let preferredEndpoint: HAEndpointKind?
    }

    private var request: Request {
        Request(
            entityID: entityID,
            availability: entityID.flatMap { container.entityStore.entity(id: $0)?.availability },
            active: isActive && scenePhase == .active,
            connected: container.homeAssistantClient.state == .connected,
            configuration: container.configurationStore.configuration,
            preferredEndpoint: container.homeAssistantClient.activeEndpoint
        )
    }

    var body: some View {
        let imageRequest = request
        return GeometryReader { proxy in
            ZStack {
                if showsBackground { Color.primary.opacity(0.055) }
                if let snapshot {
                    Image(snapshot.image, scale: 1, label: Text("Image fixe de la caméra"))
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else if let message {
                    VStack(spacing: 6) {
                        Image(systemName: "video.slash.fill").font(.title3)
                        Text(message).font(.caption).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.secondary)
                    .padding(8)
                } else {
                    ProgressView("Chargement de l’image").font(.caption)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .task(id: imageRequest, priority: .utility) { await refreshImages(imageRequest) }
    }

    @MainActor
    private func refreshImages(_ request: Request) async {
        DBoardPerformance.event("CameraImageTask")
        DBoardPerformance.tabTask(.home)
        guard request.active else { return }
        snapshot = nil
        message = nil
        guard let entityID = request.entityID else { message = "Aucune caméra configurée."; return }
        guard request.availability == .available else {
            message = request.availability == .unavailable ? "Caméra indisponible." : "Caméra absente ou état inconnu."
            return
        }
        guard request.connected else { message = "Home Assistant déconnecté."; return }
        guard let configuration = request.configuration else { message = "Adresse Home Assistant non disponible."; return }
        var failures = 0
        while !Task.isCancelled {
            do {
                let image = try await container.cameraImageClient.snapshot(
                    entityID: entityID, configuration: configuration,
                    preferredEndpoint: request.preferredEndpoint
                )
                try Task.checkCancellation()
                snapshot = image
                message = nil
                failures = 0
            } catch {
                guard !Task.isCancelled else { return }
                snapshot = nil
                let cameraError = error as? HACameraImageError
                message = cameraError?.errorDescription ?? "Image caméra inaccessible."
                failures += 1
                guard cameraError == .connection || cameraError == .unavailable else { return }
                guard failures < 3 else {
                    message = "Image inaccessible. Réessayez en rouvrant la vue."
                    return
                }
            }
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
    }
}


private func levelColor(_ level: HomeOverviewLevel) -> Color {
    switch level { case .normal: .secondary; case .active: .blue; case .attention: .orange; case .critical: .red; case .unknown: .gray; case .offline: .gray }
}
private func weatherSymbol(_ state: String?) -> String {
    switch state { case "sunny": "sun.max.fill"; case "cloudy": "cloud.fill"; case "rainy", "pouring": "cloud.rain.fill"; case "snowy": "snowflake"; case "lightning", "lightning-rainy": "cloud.bolt.rain.fill"; case "partlycloudy": "cloud.sun.fill"; default: "cloud.fill" }
}
private func weatherLabel(_ state: String) -> String { state.replacingOccurrences(of: "-", with: " ").capitalized }

#Preview("Accueil clair") { NavigationStack { HomeOverviewView() }.environment(AppContainer()).environment(AppRouter()).preferredColorScheme(.light) }
#Preview("Accueil sombre") { NavigationStack { HomeOverviewView() }.environment(AppContainer()).environment(AppRouter()).preferredColorScheme(.dark) }
