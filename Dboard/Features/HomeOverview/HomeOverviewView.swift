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
    @State private var problems: HomeProblemsState = .unavailable("Diagnostic indisponible")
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
    private var alarmStateConfirmed: Bool {
        container.homeAssistantClient.state == .connected
            && container.entityStore.syncState == .synchronized
            && container.entityStore.sessionID == container.homeAssistantClient.activeSessionID
    }
    private var alarmPresentation: HomeAlarmPresentation? {
        HomeAlarmPresentation(state: alarm.state, isConfirmed: alarmStateConfirmed, isVisible: preferences.showsAlarm)
    }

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
                .padding(.top, 3)
                .padding(.bottom, 7)
                GeometryReader { viewport in
                    ScrollView {
                        HomeDashboardSurface(alarmPresentation: alarmPresentation, animateAlarm: livingMotion) {
                            HomeDashboardVerticalLayout(minimumHeight: max(0, viewport.size.height - 2 * HomeAlarmBadgeLayout.outerPadding - 2 * HomeAlarmBadgeLayout.surfacePadding)) {
                                if !slides.isEmpty {
                                    HomeOverviewObservedContent {
                                        HomeLivingCarousel(
                                            slides: slides,
                                            autoAdvanceEnabled: preferences.automaticallyAdvancesSlides && container.themeManager.animationsEnabled,
                                            resourcesActive: livingResourcesActive
                                        ) { slide in
                                            HomeOverviewObservedContent { carouselSlide(slide) }
                                        }
                                    }
                                    .livingEntrance(entrance, order: 1, enabled: allowsMotion)
                                }
                                HomeOverviewObservedContent { compactIndicators }
                                    .livingEntrance(entrance, order: 2, enabled: allowsMotion)
                                if preferences.showsEnergy {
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
                        .padding(.vertical, HomeAlarmBadgeLayout.outerPadding)
                    }
                    .scrollIndicators(.hidden)
                    .scrollEdgeEffectHidden(true, for: .top)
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
            HomeProblemsObservation(
                active: scenePhase == .active && ((isOverviewVisible && preferences.showsSlideProblems) || detail == .problems),
                state: $problems
            )
        }
        .onChange(of: container.homeOverviewPreferences.preferences) { _, _ in refresh() }
        .sheet(item: $detail, onDismiss: { cameraPlayback.releaseSheet() }) { item in detailSheet(item) }
        .animation(allowsMotion ? AnimationTokens.state : nil, value: lights)
        .animation(allowsMotion ? AnimationTokens.state : nil, value: openings)
        .animation(allowsMotion ? AnimationTokens.state : nil, value: alarm)
        .animation(allowsMotion ? AnimationTokens.state : nil, value: store.focusedCamera)
    }

    private var livingResourcesActive: Bool {
        isOverviewVisible && panelVisible && scenePhase == .active && detail == nil
    }

    private var livingMotion: Bool { allowsMotion && livingResourcesActive }

    private var sceneAccent: Color {
        switch globalLevel {
        case .critical: .red
        case .attention, .active: .orange
        case .offline, .unknown: .gray
        case .normal: .cyan
        }
    }

    private var vehicle: VehicleSnapshot { VehicleSnapshot(store: container.entityStore) }

    private var slides: [HomeLivingSlide] {
        let manual = preferences.orderedSlides.filter { preferences[keyPath: $0.visibilityKeyPath] }
        guard preferences.automaticallyHidesInactiveSlides,
              container.homeAssistantClient.state == .connected,
              container.entityStore.sessionID == container.homeAssistantClient.activeSessionID,
              container.entityStore.syncState == .synchronized else { return manual }
        return manual.filter { slide in
            switch slide {
            case .calendar:
                let summary = calendarSummary
                return !summary.isComplete || !summary.events.isEmpty
            case .media:
                guard let player = entity(preferences.mediaPlayerEntityID), player.availability == .available,
                      ["playing", "paused", "idle", "off", "standby", "on"].contains(player.state) else { return true }
                return player.state == "playing"
            case .problems:
                if case let .ready(report) = problems { return !report.problems.isEmpty }
                return true
            default: return true
            }
        }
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
                footnote: [houseSlideFootnote, openingPresentation.names.isEmpty ? "" : container.homeAssistantClient.state.shortDescription]
                    .filter { !$0.isEmpty }.joined(separator: "\n"), symbol: "house.fill", accent: sceneAccent)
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
        case .problems:
            Button { detail = .problems } label: {
                HomeSlideScene(category: "Problèmes", headline: "", supporting: "", footnote: "",
                    symbol: problemsSymbol, accent: problemsAccent,
                    customContent: AnyView(HomeProblemsSlideContent(state: problems)))
            }.buttonStyle(HomeLivingPressStyle()).accessibilityHint("Afficher tous les problèmes")
        case .media:
            Button {
                let id = preferences.mediaPlayerEntityID
                let snapshot = HAAppleTVSnapshot(entity: entity(id), selectedEntityID: id)
                guard container.homeAssistantClient.state == .connected,
                      container.entityStore.syncState == .synchronized,
                      snapshot.canOpenMediaSheet else { return }
                detail = .media
            } label: {
                HomeSlideScene(category: "Média", headline: "", supporting: "", footnote: "",
                    symbol: "play.rectangle.fill", accent: .purple,
                    customContent: AnyView(HomeMediaSlideContent()))
            }.buttonStyle(HomeLivingPressStyle()).accessibilityHint("Ouvrir le lecteur multimédia")
        case .camera:
            Button {
                cameraPlayback.sheetPresented = true
                detail = .camera
            } label: {
                HomeSlideScene(category: "Caméra", headline: "", supporting: "", footnote: "",
                    symbol: "video.fill", accent: .blue,
                    customContent: AnyView(HomeCameraSlideContent(focus: store.focusedCamera)),
                    backgroundContent: AnyView(HomeCameraSlideBackground(focus: store.focusedCamera)))
            }.buttonStyle(HomeLivingPressStyle()).accessibilityHint("Afficher la caméra")
        case .openings:
            Button { detail = .additionalOpenings } label: {
                HomeSlideScene(category: "Portail / Garage", headline: "", supporting: "", footnote: "",
                    symbol: "door.garage.closed", accent: homeOpeningAccent,
                    customContent: AnyView(HomeOpeningSlideContent(ids: preferences.additionalOpeningIDs)))
            }.buttonStyle(HomeLivingPressStyle()).accessibilityHint("Afficher les ouvrants")
        case .vehicle:
            let snapshot = vehicle
            Button { detail = .vehicle } label: {
                HomeSlideScene(category: "Mégane E-Tech", headline: snapshot.status.label,
                    supporting: [snapshot.measurement("batterie") == "—" ? nil : "Batterie " + snapshot.measurement("batterie"), snapshot.measurement("autonomie_de_la_batterie") == "—" ? nil : "Autonomie " + snapshot.measurement("autonomie_de_la_batterie")].compactMap { $0 }.joined(separator: " · "),
                    footnote: "Votre véhicule", symbol: "car.side.fill", accent: snapshot.status.color, headerImage: "Megane")
            }
            .buttonStyle(HomeLivingPressStyle())
            .accessibilityHint("Afficher le véhicule")
        }
    }

    private var homeOpeningAccent: Color {
        guard container.homeAssistantClient.state == .connected,
              container.entityStore.sessionID == container.homeAssistantClient.activeSessionID,
              container.entityStore.syncState == .synchronized else { return .secondary }
        let ids = Set(preferences.additionalOpeningIDs.filter { !$0.isEmpty })
        let states = ids.map { id in
            let source = entity(id)
            return homeOpeningState(id: id, state: source?.state ?? "unknown", availability: source?.availability ?? .unknown)
        }
        if states.contains("Ouvert") { return .red }
        if states.contains("Ouverture en cours") || states.contains("Fermeture en cours") { return .orange }
        if !states.isEmpty && states.allSatisfy({ $0 == "Fermé" }) { return .green }
        return .secondary
    }

    private var problemsSymbol: String {
        if case let .ready(report) = problems {
            return report.problems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        }
        return "questionmark.circle"
    }

    private var problemsAccent: Color {
        if case let .ready(report) = problems { return report.problems.isEmpty ? .green : .orange }
        return .gray
    }

    private var openingPresentation: HomeOpeningPresentation {
        HomeOpeningPresentation(summary: openings, preferences: preferences, entities: openingEntities)
    }

    private var houseSlideFootnote: String {
        var parts: [String] = []
        if let count = lights.activeCount {
            if count > 0 { parts.append("\(count) lumière(s) allumée(s)") }
        } else { parts.append(lights.fallbackState ?? "Lumières indisponibles") }
        if let count = openings.activeCount {
            if count > 0 { parts.append("\(count) ouvrant(s) ouvert(s)") }
        } else { parts.append(openings.fallbackState ?? "Ouvrants indisponibles") }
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
        let presentation = alarmPresentation
        return Button { detail = .alarm } label: {
            Image(systemName: "shield.fill")
                .font(.title3.weight(.medium))
                .foregroundStyle(presentation?.color(for: colorScheme) ?? alarmShieldColor)
                .symbolEffect(.bounce, value: alarm.state)
                .frame(width: max(44, headerBubbleHeight), height: max(44, headerBubbleHeight))
                .glassEffect(.regular.interactive(), in: .circle)
                .overlay {
                    if let presentation {
                        HomeActiveGlow(shape: Circle(), color: presentation.color(for: colorScheme))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .transition(.opacity)
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(HomeLivingPressStyle())
        .accessibilityLabel("Sécurité : " + (alarmStateConfirmed ? (presentation?.label ?? alarm.label) : "État non confirmé"))
        .accessibilityHint("Afficher le détail de l’alarme")
    }

    private var alarmShieldColor: Color {
        guard alarmStateConfirmed else { return .gray }
        switch alarm.state {
        case "disarmed", "triggered": return .red
        default: return .gray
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
        case .problems: HomeProblemsSheet(state: problems)
        case .media: AppleTVMediaSheet()
        case .additionalOpenings:
            HomeOpeningsDetailView(entities: Array(Set(preferences.additionalOpeningIDs.filter { !$0.isEmpty })).sorted().map { id in
                let source = entity(id)
                return HomeEntityStatus(id: id, name: source?.attributes["friendly_name"]?.stringValue ?? id,
                    state: source?.state ?? "unknown", availability: source?.availability ?? .unknown)
            }, showsAllStates: true)
        case .lights: HomeLightsDetailView(entities: lights.entities)
        case .openings: HomeOpeningsDetailView(entities: openings.entities)
        case .alarm: HomeAlarmDetailView(entityID: preferences.alarmEntityID)
        case .camera: HomeCameraDetailView(store: store, playback: cameraPlayback)
        case .solar: SolarOverviewView()
        case .weather: WeatherOverviewView()
        case .climate: IndoorTemperatureOverviewView()
        case .vehicle:
            DboardSheetContainer(title: "Mégane E-Tech") {
                VehicleOverviewView()
            }
            .presentationDetents([.large])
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

/// Only this non-layout view observes store revisions. Reading the dictionaries in the
/// task transfers COW snapshots; all enumeration runs on the preparation actor.
private struct HomeProblemsObservation: View {
    @Environment(AppContainer.self) private var container
    let active: Bool
    @Binding var state: HomeProblemsState
    @State private var preparation = HomeProblemsPreparation()
    @State private var completedRequest: Request?
    @State private var completedReport: HomeProblemsReport?

    private struct Request: Equatable {
        let session: UUID?
        let revision: Int
        let registryRevision: Int
        let synchronization: HAEntitySyncState
        let connected: Bool
    }

    private var request: Request? {
        guard active else { return nil }
        return Request(session: container.entityStore.sessionID,
            revision: container.entityStore.revision,
            registryRevision: container.entityCatalog.revision,
            synchronization: container.entityStore.syncState,
            connected: container.homeAssistantClient.state == .connected)
    }

    var body: some View {
        let input = request
        Color.clear.allowsHitTesting(false)
            .task(id: input) {
                guard let input else {
                    state = .unavailable("Diagnostic indisponible")
                    completedRequest = nil
                    completedReport = nil
                    return
                }
                guard input.connected else {
                    state = .unavailable("Home Assistant déconnecté")
                    return
                }
                guard input.synchronization == .synchronized else {
                    if case let .failed(message) = input.synchronization {
                        state = .unavailable(message)
                    } else {
                        state = .unavailable("En attente de la synchronisation Home Assistant")
                    }
                    return
                }
                if input == completedRequest, let report = completedReport {
                    state = .ready(report)
                    return
                }
                if completedRequest?.session != input.session || completedReport == nil {
                    state = .loading
                }
                do {
                    let report = try await preparation.prepare(
                        entities: container.entityStore.entitiesByID,
                        catalog: container.entityCatalog.entriesByID
                    )
                    try Task.checkCancellation()
                    guard input == request else { return }
                    completedRequest = input
                    completedReport = report
                    state = .ready(report)
                } catch is CancellationError {
                    // A newer revision or leaving Home cancels obsolete work.
                } catch {
                    state = .unavailable("Impossible de préparer le diagnostic")
                }
            }
    }
}

private struct HomeProblemsSlideContent: View {
    let state: HomeProblemsState

    var body: some View {
        switch state {
        case .loading:
            VStack(alignment: .leading, spacing: 8) {
                Text("Diagnostic indisponible").font(.headline)
                ProgressView("Analyse en cours…").font(.caption)
            }
        case let .unavailable(message):
            VStack(alignment: .leading, spacing: 8) {
                Text("Diagnostic indisponible").font(.headline)
                if message != "Diagnostic indisponible" {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        case let .ready(report):
            VStack(alignment: .leading, spacing: 4) {
                Text("\(report.problems.count) problème\(report.problems.count > 1 ? "s" : "")")
                    .font(.title3.weight(.semibold)).monospacedDigit()
                if report.problems.isEmpty {
                    Text("Aucun problème détecté").font(.subheadline)
                } else {
                    ForEach(report.preview) { problem in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(problem.name).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(problem.category.title + " · " + problem.value)
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if report.problems.count > 3 {
                        Text("+ \(report.problems.count - 3) autres").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct HomeProblemsSheet: View {
    let state: HomeProblemsState

    var body: some View {
        DboardSheetContainer(title: "Problèmes") {
            switch state {
            case .loading:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Analyse en cours…").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .unavailable(message):
                ContentUnavailableView("Diagnostic indisponible", systemImage: "exclamationmark.triangle",
                    description: Text(message))
            case let .ready(report):
                List {
                    if report.problems.isEmpty {
                        Section {
                            Label("Aucun problème détecté", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }
                    ForEach(report.groups) { group in
                        Section(group.category.title) {
                            ForEach(group.problems) { problem in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(problem.name).font(.body.weight(.medium))
                                    Text(problem.value).font(.subheadline).foregroundStyle(.secondary)
                                    Text(problem.id).font(.caption).foregroundStyle(.secondary)
                                }.accessibilityElement(children: .combine)
                            }
                        }
                    }
                    Section {
                        Text("Diagnostic limité aux entités suivies par DBoard et aux informations fournies par Home Assistant.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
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

private enum HomeOverviewDetail: String, Identifiable { case lights, openings, alarm, camera, weather, climate, solar, calendar, vehicle, media, additionalOpenings, problems; var id: String { rawValue } }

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
                    // Keep the full poster's color balance for the global backdrop.
                    .saturation(usesFullArtwork ? 1 : (colorScheme == .dark ? 1.9 : 1.65))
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

/// Presentation only: a status must belong to the currently synchronized HA session.
nonisolated enum HomeAlarmPresentation: String, CaseIterable, Sendable {
    case home = "armed_home"
    case away = "armed_away"
    case night = "armed_night"
    case vacation = "armed_vacation"
    case customBypass = "armed_custom_bypass"
    case arming, pending, triggered

    init?(state: String, isConfirmed: Bool, isVisible: Bool) {
        guard isConfirmed, isVisible else { return nil }
        self.init(rawValue: state)
    }

    var label: String {
        switch self {
        case .home: "Alarme activée · Présence"
        case .away: "Alarme activée · Absence"
        case .night: "Alarme activée · Nuit"
        case .vacation: "Alarme activée · Vacances"
        case .customBypass: "Alarme activée · Personnalisée"
        case .arming: "Armement en cours"
        case .pending: "Alarme · Temporisation"
        case .triggered: "Alarme déclenchée"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .away: "shield.fill"
        case .night: "moon.stars.fill"
        case .vacation: "suitcase.fill"
        case .customBypass: "shield.lefthalf.filled"
        case .arming, .pending: "clock.fill"
        case .triggered: "exclamationmark.shield.fill"
        }
    }

    var pulses: Bool {
        self == .arming || self == .pending || self == .triggered
    }

    @MainActor func color(for scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        switch self {
        case .home: return dark ? Color(red: 0.30, green: 0.66, blue: 1) : .blue
        case .away: return dark ? Color(red: 1, green: 0.32, blue: 0.40) : Color(red: 0.85, green: 0.12, blue: 0.22)
        case .night: return dark ? Color(red: 0.72, green: 0.59, blue: 1) : .indigo
        case .vacation: return .teal
        case .customBypass: return .purple
        case .arming, .pending: return .orange
        case .triggered: return .red
        }
    }
}

/// Shared with the existing viewport calculation: the badge straddles the top edge,
/// fitting in the original outer and inner margins regardless of the visible blocks.
enum HomeAlarmBadgeLayout {
    static let outerPadding: CGFloat = 12
    static let surfacePadding: CGFloat = 18
    static let height: CGFloat = 26
    static let topOffset: CGFloat = -10
}

/// Draw only the outline, never the card contents or their glass. The two independent
/// blurred strokes provide a near glow and a wider halo, plus a crisp active contour.
private struct HomeActiveGlow<Outline: InsettableShape>: View {
    @Environment(\.colorScheme) private var colorScheme
    let shape: Outline
    let color: Color
    var intensity: Double = 1

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            shape.stroke(color.opacity(dark ? 0.55 : 0.30), lineWidth: 7)
                .blur(radius: dark ? 12 : 9)
                .opacity(intensity)
            shape.stroke(color.opacity(dark ? 0.90 : 0.65), lineWidth: 4)
                .blur(radius: dark ? 4 : 3)
                .opacity(intensity)
            shape.strokeBorder(color.opacity(dark ? 0.80 : 0.55), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct HomeAlarmBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let presentation: HomeAlarmPresentation

    var body: some View {
        let tint = presentation.color(for: colorScheme)
        let label = Label {
            Text(presentation.label)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        } icon: {
            Image(systemName: presentation.symbol)
                .foregroundStyle(tint)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.primary)
        // The shield retains the full accessible status at all Dynamic Type sizes.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 12)
        .frame(height: HomeAlarmBadgeLayout.height)
        Group {
            if reduceTransparency {
                label.background(Color(.secondarySystemGroupedBackground), in: Capsule())
            } else {
                label.glassEffect(.regular, in: Capsule())
            }
        }
        .overlay {
            Capsule().strokeBorder(tint.opacity(colorScheme == .dark ? 0.80 : 0.55), lineWidth: 1)
        }
        .padding(.horizontal, 8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct HomeAlarmDashboardDecoration: View {
    @Environment(\.colorScheme) private var colorScheme
    let presentation: HomeAlarmPresentation
    let animateAlarm: Bool

    var body: some View {
        Group {
            if presentation.pulses && animateAlarm {
                // Only transient/triggered states request animation frames.
                TimelineView(.animation(minimumInterval: 0.1)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate * .pi / 1.4
                    glow(intensity: 0.80 + 0.20 * sin(phase))
                }
            } else {
                glow(intensity: 1)
            }
        }
        .overlay(alignment: .top) {
            HomeAlarmBadge(presentation: presentation)
                .offset(y: HomeAlarmBadgeLayout.topOffset)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func glow(intensity: Double) -> some View {
        HomeActiveGlow(shape: RoundedRectangle(cornerRadius: 28),
                       color: presentation.color(for: colorScheme), intensity: intensity)
    }
}

/// One native glass surface; the Apple TV ambient backdrop stays behind the dashboard UI.
/// The alarm is an overlay, not a measured block of HomeDashboardVerticalLayout.
struct HomeDashboardSurface<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let alarmPresentation: HomeAlarmPresentation?
    let animateAlarm: Bool
    let content: Content

    init(alarmPresentation: HomeAlarmPresentation? = nil, animateAlarm: Bool = false,
         @ViewBuilder content: () -> Content) {
        self.alarmPresentation = alarmPresentation
        self.animateAlarm = animateAlarm
        self.content = content()
    }

    var body: some View {
        let dashboard = content.padding(HomeAlarmBadgeLayout.surfacePadding).frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if reduceTransparency {
                dashboard.background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 28))
            } else {
                dashboard.glassEffect(.regular, in: .rect(cornerRadius: 28))
            }
        }
        .overlay {
            if let alarmPresentation {
                HomeAlarmDashboardDecoration(presentation: alarmPresentation, animateAlarm: animateAlarm)
                    .transition(.opacity)
            }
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
        .buttonStyle(HomeDashboardCardStyle(activeGlow: (summary.activeCount ?? 0) > 0 ? glowColor : nil))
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
    let activeGlow: Color?

    init(activeGlow: Color? = nil) {
        self.activeGlow = activeGlow
    }

    private var motion: Bool {
        container.homeOverviewPreferences.preferences.contextualAnimations && container.themeManager.allowsMotion(systemReduceMotion: reduceMotion)
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(13)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(.rect(cornerRadius: 18))
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
            .overlay {
                if let activeGlow {
                    HomeActiveGlow(shape: RoundedRectangle(cornerRadius: 18), color: activeGlow)
                        .transition(.opacity)
                }
            }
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

/// Uses the artwork already loaded by HomeView; this slide performs no media I/O.
private struct HomeMediaSlideContent: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dashboardAmbience) private var ambience

    var body: some View {
        let preferences = container.homeOverviewPreferences.preferences
        let media = HAAppleTVSnapshot(entity: container.entityStore.entity(id: preferences.mediaPlayerEntityID), selectedEntityID: preferences.mediaPlayerEntityID)
        let source = HAAppleTVSnapshot(entity: container.entityStore.entity(id: preferences.artworkMediaPlayerEntityID), selectedEntityID: preferences.artworkMediaPlayerEntityID)
        if !media.isPlaying {
            GeometryReader { proxy in
                Image(systemName: "apple.logo")
                    .resizable().scaledToFit()
                    .foregroundStyle(.secondary)
                    .frame(width: max(0, min(proxy.size.width, proxy.size.height) * 0.8),
                           height: max(0, min(proxy.size.width, proxy.size.height) * 0.8))
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .accessibilityLabel("Aucune lecture en cours")
            }
        } else {
            HStack(spacing: 14) {
                ZStack {
                    if media.hasMedia, let identity = media.artworkIdentity(from: source),
                       ambience?.identity == identity, let artwork = ambience?.artwork {
                        Image(artwork.image, scale: 1, label: Text("Pochette du média"))
                            .resizable().scaledToFill()
                    } else {
                        Image(systemName: media.fallbackSymbol)
                            .font(.system(size: media.fallbackSymbol == "apple.logo" ? 76 : 48, weight: .regular))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(media.hasMedia ? media.sheetTitle : "Aucune lecture en cours")
                        .font(.headline).lineLimit(2)
                    Text(media.hasMedia ? media.sheetSubtitle : media.playerName)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Text(media.isPlaying ? "En lecture" : media.subtitle)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let position = media.position, let duration = media.duration {
                        ProgressView(value: position, total: duration).tint(.purple)
                            .accessibilityLabel("Progression du média")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
        }
    }
}


private struct HomeCameraSlideBackground: View {
    @Environment(\.homeSlideResourcesActive) private var active
    let focus: HomeCameraFocus

    var body: some View {
        ZStack {
            Color.black.opacity(0.65)
            if active {
                HomeCameraImageView(entityID: focus.association?.cameraEntityID, isActive: true,
                    contentMode: .fill, showsBackground: false, refreshesContinuously: false)
                    .foregroundStyle(.white)
                    .id(focus.association?.cameraEntityID)
            }
        }
        .overlay {
            LinearGradient(colors: [.black.opacity(0.4), .black.opacity(0.15), .black.opacity(0.8)],
                startPoint: .top, endPoint: .bottom)
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct HomeCameraSlideContent: View {
    let focus: HomeCameraFocus

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer(minLength: 0)
            Label(focus.association?.name ?? "Aucune caméra configurée", systemImage: "video.fill")
                .font(.headline).lineLimit(2)
            if focus.isDetection {
                Label("Activité détectée", systemImage: "sensor.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .foregroundStyle(.white)
    }
}

private struct HomeOpeningSlideContent: View {
    @Environment(AppContainer.self) private var container
    let ids: [String]
    private var sources: [String] { Array(Set(ids.filter { !$0.isEmpty })).sorted() }

    var body: some View {
        let garage = sources.filter { $0.localizedCaseInsensitiveContains("garage") }
        let other = sources.filter { !garage.contains($0) }
        if sources.isEmpty {
            Label("Aucun ouvrant configuré", systemImage: "door.garage.closed")
                .font(.subheadline).foregroundStyle(.secondary)
        } else {
            VStack(spacing: 12) {
                if !other.isEmpty { zone(other, title: "Portail", symbol: "door.left.hand.open") }
                if !other.isEmpty && !garage.isEmpty { Divider() }
                if !garage.isEmpty { zone(garage, title: "Garage", symbol: "door.garage.closed") }
            }
        }
    }

    private func zone(_ ids: [String], title: String, symbol: String) -> some View {
        let synchronized = container.homeAssistantClient.state == .connected
            && container.entityStore.sessionID == container.homeAssistantClient.activeSessionID
            && container.entityStore.syncState == .synchronized
        return HStack(spacing: 12) {
            Image(systemName: symbol).font(.title2).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                ForEach(ids, id: \.self) { id in
                    let entity = container.entityStore.entity(id: id)
                    let state = synchronized
                        ? homeOpeningState(id: id, state: entity?.state ?? "unknown", availability: entity?.availability ?? .unknown)
                        : "Inconnu"
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            if ids.count > 1 {
                                Text(entity?.friendlyName ?? id).font(.caption.weight(.medium)).lineLimit(1)
                            }
                            Text(state).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Circle().fill(state == "Ouvert" ? Color.red : state == "Fermé" ? .green : state.contains("cours") ? .orange : .secondary)
                            .frame(width: 6, height: 6).accessibilityHidden(true)
                    }
                    .accessibilityLabel("\(entity?.friendlyName ?? id), \(state)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}


private func homeOpeningState(id: String, state: String, availability: HAEntityAvailability) -> String {
    guard availability == .available else { return availability == .unavailable ? "Indisponible" : "Inconnu" }
    switch state {
    case "open": return "Ouvert"
    case "closed": return "Fermé"
    case "opening": return "Ouverture en cours"
    case "closing": return "Fermeture en cours"
    case "on" where id.hasPrefix("binary_sensor."): return "Ouvert"
    case "off" where id.hasPrefix("binary_sensor."): return "Fermé"
    default: return "Inconnu"
    }
}


private extension EnvironmentValues {
    @Entry var homeSlideHeight: CGFloat? = nil
    @Entry var homeSlideResourcesActive = false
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
    var customContent: AnyView? = nil
    var backgroundContent: AnyView? = nil
    var headerImage: String? = nil
    @Environment(\.calendar) private var environmentCalendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale

    private var motion: Bool {
        container.homeOverviewPreferences.preferences.contextualAnimations && container.themeManager.allowsMotion(systemReduceMotion: reduceMotion)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Text(category).font(.subheadline.weight(.medium))
                    .foregroundStyle(backgroundContent == nil ? Color.secondary : .white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let headerImage {
                    Image(headerImage).resizable().scaledToFit()
                        .visualEffect { image, geometry in
                            image.scaleEffect(1.10).offset(x: geometry.size.width * 0.20)
                        }
                        .frame(width: 153, height: symbolSize * 1.18)
                        .frame(width: 153, height: symbolSize)
                        .offset(x: 6)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: symbol).font(.system(size: symbolSize, weight: .light))
                        .symbolRenderingMode(.hierarchical).foregroundStyle(accent)
                        .symbolEffect(.bounce, value: symbol)
                        .accessibilityHidden(true)
                }
            }
            if let customContent {
                customContent.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let calendarSummary {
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
        .fixedSize(horizontal: false, vertical: calendarSummary == nil && customContent == nil)
        .background {
            if calendarSummary == nil && customContent == nil {
                GeometryReader { proxy in
                    Color.clear.preference(key: HomeSlideIntrinsicHeight.self, value: proxy.size.height)
                }
            }
        }
        .frame(height: calendarSummary == nil && customContent == nil ? nil : (sharedHeight ?? 240), alignment: .top)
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
                .overlay {
                    if let backgroundContent {
                        backgroundContent.clipShape(RoundedRectangle(cornerRadius: 22))
                    }
                }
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
    let autoAdvanceEnabled: Bool
    let resourcesActive: Bool
    @ViewBuilder let content: (HomeLivingSlide) -> SlideContent
    @State private var carouselVisible = false
    @State private var selection: HomeLivingSlide?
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
        Playback(active: autoAdvanceEnabled && resourcesActive && carouselVisible && !voiceOver && !reduceMotion && !dynamicTypeSize.isAccessibilitySize && slides.count > 1,
                 slides: slides, manual: manualScrolling, resumeAt: resumeAt)
    }

    private var pageHeight: CGFloat {
        slides.compactMap { heights[$0] }.max() ?? initialPageHeight
    }

    private var pagination: some View {
        GeometryReader { proxy in
            let naturalWidth = CGFloat(slides.count * 5 + 11 + max(0, slides.count - 1) * 7)
            let scale = min(1, max(0, proxy.size.width) / max(1, naturalWidth))
            HStack(spacing: 7 * scale) {
                ForEach(slides) { slide in
                    Capsule().fill(selection == slide ? Color.primary.opacity(0.65) : Color.secondary.opacity(0.22))
                        .frame(width: (selection == slide ? 16 : 5) * scale, height: 5)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 44) // Preserve the existing vertical layout, without touch targets.
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Slideshow")
        .accessibilityValue(selection.map { slide in
            "\(slide.title), page \((slides.firstIndex(of: slide) ?? 0) + 1) sur \(slides.count)"
        } ?? "Aucune page")
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal) {
                // Relative widths exclude the scroll content margins, keeping the glass inset and centered.
                HStack(alignment: .top, spacing: 10) {
                    ForEach(slides) { slide in
                        content(slide)
                            .environment(\.homeSlideHeight, pageHeight)
                            .environment(\.homeSlideResourcesActive, resourcesActive && carouselVisible && selection == slide)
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
            .contentMargins(.horizontal, 4, for: .scrollContent)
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
                pagination
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: selection)
                // Keep the dashboard spacing while the indicators stay purely visual.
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
    var showsAllStates = false
    private var opened: [HomeEntityStatus] { entities.filter { $0.availability == .available && ["on", "open", "opening"].contains($0.state) } }
    private var unavailable: [HomeEntityStatus] { entities.filter { $0.availability != .available } }
    var body: some View { DboardSheetContainer(title: showsAllStates ? "Portail / Garage" : "Ouvrants ouverts") { List {
        if showsAllStates {
            if entities.isEmpty { ContentUnavailableView("Aucun ouvrant configuré", systemImage: "door.garage.closed") }
            ForEach(entities) { opening in
                LabeledContent(opening.name, value: homeOpeningState(id: opening.id, state: opening.state, availability: opening.availability))
            }
        } else {
            if opened.isEmpty && unavailable.isEmpty { ContentUnavailableView("Tous les ouvrants surveillés sont fermés", systemImage: "door.left.hand.closed") }
            if !opened.isEmpty { Section("Ouverts") { ForEach(opened) { Label($0.name, systemImage: openingSymbol($0.id)) } } }
            if !unavailable.isEmpty { Section("Inconnus ou indisponibles") { ForEach(unavailable) { opening in VStack(alignment: .leading) { Text(opening.name); Text(opening.id).font(.caption).foregroundStyle(.secondary) } } } }
        }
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
    @State private var selectedDetent: PresentationDetent = .large
    @State private var appeared = false
    @State private var cameraID: String?
    @State private var cameraName: String?
    let store: HomeOverviewStore
    let playback: HomeCameraPlaybackSession
    private var focus: HomeCameraFocus { store.focusedCamera }

    var body: some View {
        DboardSheetContainer(title: cameraName ?? "Caméra") {
            GeometryReader { geometry in
                HomeCameraSheetVideo(entityID: cameraID, playback: playback,
                    aspectRatio: max(geometry.size.width / max(geometry.size.height, 1), 0.1))
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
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
    var refreshesContinuously = true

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
            guard refreshesContinuously else { return }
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
private func weatherLabel(_ state: String) -> String {
    switch state.lowercased() {
    case "cloudy": "Nuageux"
    case "partlycloudy": "Partiellement nuageux"
    case "sunny": "Ensoleillé"
    case "clear-night": "Nuit dégagée"
    case "rainy": "Pluvieux"
    case "pouring": "Fortes pluies"
    case "snowy": "Neigeux"
    case "snowy-rainy": "Pluie et neige"
    case "fog": "Brouillard"
    case "windy": "Venteux"
    case "windy-variant": "Vent variable"
    case "lightning": "Orageux"
    case "lightning-rainy": "Orages et pluie"
    case "hail": "Grêle"
    case "exceptional": "Conditions exceptionnelles"
    default: state.replacingOccurrences(of: "-", with: " ").capitalized
    }
}

#Preview("Accueil clair") { NavigationStack { HomeOverviewView() }.environment(AppContainer()).environment(AppRouter()).preferredColorScheme(.light) }
#Preview("Accueil sombre") { NavigationStack { HomeOverviewView() }.environment(AppContainer()).environment(AppRouter()).preferredColorScheme(.dark) }
