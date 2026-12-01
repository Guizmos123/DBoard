import SwiftUI

/// Fixed lighting overview. Uses the application's existing synchronized entity store.
struct LightsOverviewView: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        List {
            section("Lampes") {
                ForEach(LightDefinition.ribbons) { definition in
                    lightRow {
                        HorizontalLightCard(definition: definition)
                    }
                }
                grid(LightDefinition.lamps, columns: 3, ambience: .lamps)
                lightRow {
                    HorizontalLightCard(definition: LightDefinition.sofa)
                }
            }
            section("Lumières") {
                grid(LightDefinition.interior, columns: 3, ambience: .interior)
            }
            section("Extérieur") {
                grid(LightDefinition.exterior, columns: 4, ambience: .exterior)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(.custom(12))
        .listRowSpacing(0)
        .scrollContentBackground(.hidden)
        .contentMargins(.vertical, 16, for: .scrollContent)
    }

    private func section<Content: View>(
        _ title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        Section {
            content()
        } header: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
    }

    private func lightRow<Content: View>(
        bottomSpacing: CGFloat = 12, @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: bottomSpacing, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private func grid(
        _ definitions: [LightDefinition], columns: Int, ambience: LightAmbience
    ) -> some View {
        ForEach(Array(stride(from: 0, to: definitions.count, by: columns)), id: \.self) { start in
            lightRow(bottomSpacing: start + columns < definitions.count ? 8 : 12) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(definitions[start..<min(start + columns, definitions.count)]) { definition in
                        CompactLightCard(
                            definition: definition,
                            ambience: ambience
                        )
                    }
                }
            }
        }
    }
}

private struct LightDefinition: Identifiable {
    let name: String
    let id: String

    static let lamps = [
        Self(name: "Led", id: "switch.lampe_led"),
        Self(name: "Guirlande", id: "switch.lampe_guirlande"),
        Self(name: "Chevet", id: "switch.lampe_chevet")
    ]
    static let ribbons = [
        Self(name: "Ruban Salon", id: "light.ruban_led"),
        Self(name: "Ruban TV", id: "light.ruban_tv"),
        Self(name: "Ruban Samuel", id: "light.ruban_samuel"),
        Self(name: "Ruban Louis", id: "light.ruban_louis")
    ]
    static let sofa = Self(name: "Canapé", id: "light.lampe_canape")
    static let interior = [
        Self(name: "Salon", id: "switch.lumiere_salon"),
        Self(name: "Salle Manger", id: "switch.lumiere_salle_a_manger"),
        Self(name: "Buanderie", id: "light.lumiere_buanderie"),
        Self(name: "Couloir", id: "light.lumiere_couloir"),
        Self(name: "SdB", id: "light.lumiere_salle_de_bain"),
        Self(name: "WC", id: "light.lumiere_wc"),
        Self(name: "Louis", id: "light.lumiere_chambre_louis"),
        Self(name: "Samuel", id: "light.lumiere_chambre_samuel"),
        Self(name: "Parents", id: "light.lumiere_chambre_parentale"),
        Self(name: "Dressing", id: "light.lumiere_dressing"),
        Self(name: "Cuisine", id: "light.lumiere_cuisine"),
        Self(name: "Garage", id: "light.lumiere_garage")
    ]
    static let exterior = [
        Self(name: "Abris", id: "light.lumiere_abris"),
        Self(name: "Nord", id: "light.lumiere_ext_cote"),
        Self(name: "Garage", id: "light.lumiere_ext_garage"),
        Self(name: "Terrasse", id: "light.lumiere_ext_terrasse")
    ]
}

private enum LightAmbience {
    case lamps, interior, exterior

    func color(for scheme: ColorScheme) -> Color {
        switch self {
        case .lamps: scheme == .dark ? Color(red: 0.76, green: 0.63, blue: 1) : Color(red: 0.49, green: 0.32, blue: 0.75)
        case .interior: SemanticColor.lighting.color(for: scheme)
        case .exterior: scheme == .dark ? Color(red: 1, green: 0.65, blue: 0.40) : Color(red: 0.78, green: 0.36, blue: 0.13)
        }
    }
}

private enum LightState: Equatable {
    case on, off, unknown, unavailable

    init(entity: HAEntity?) {
        switch entity?.state {
        case "on": self = .on
        case "off": self = .off
        case "unavailable": self = .unavailable
        default: self = .unknown
        }
    }

    var label: String {
        switch self {
        case .on: "Allumée"
        case .off: "Éteinte"
        case .unknown: "Inconnu"
        case .unavailable: "Indisponible"
        }
    }

    var symbol: String {
        switch self {
        case .on: "lightbulb.fill"
        case .off: "lightbulb"
        case .unknown: "questionmark.circle"
        case .unavailable: "wifi.slash"
        }
    }

    var visualState: CardVisualState {
        switch self {
        case .on: .active
        case .off, .unknown: .inactive
        case .unavailable: .unavailable
        }
    }
}

private struct LightSurface<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: LightState
    let ambience: LightAmbience
    var contentPadding: CGFloat = LayoutTokens.cardPadding
    @ViewBuilder let content: Content

    var body: some View {
        PowerCardSurface(isOn: state == .on, isUnavailable: state == .unavailable,
            tint: ambience.color(for: colorScheme), contentPadding: contentPadding) {
            content
        }
    }
}

/// Shared conversion keeps HA's 0–255 value as the source, including an unknown value.
nonisolated enum LightingBrightness {
    // 1% of HA's 255-step scale rounds to 3. Source states can still contain zero.
    static let minimumValue: UInt8 = 3

    static func commandValue(_ rawValue: Double) -> UInt8 {
        guard rawValue.isFinite else { return minimumValue }
        return UInt8(min(255, max(Double(minimumValue), rawValue)).rounded())
    }

    static func commandValue(percentage: Double) -> UInt8 {
        guard percentage.isFinite else { return minimumValue }
        return commandValue(min(100, max(1, percentage)) / 100 * 255)
    }

    static func value(entity: HAEntity?) -> Double? {
        guard let entity, ["on", "off"].contains(entity.state),
              case let .number(value) = entity.attributes["brightness"],
              value.isFinite, (0...255).contains(value) else { return nil }
        return value
    }

    static func percentage(_ value: Double) -> Int { Int((value / 255 * 100).rounded()) }
}

private func lightingFeedback(_ status: HACommandStatus?, fallback: String, busy: Bool) -> String {
    if busy {
        if case let .sending(action) = status { return "Demandé : \(action)…" }
        return "Confirmation HA…"
    }
    switch status {
    case let .failed(_, message), let .uncertain(_, message): return message
    case .sending, .accepted: return "Envoi…"
    default: return fallback
    }
}

private struct CompactLightCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.colorScheme) private var colorScheme
    let definition: LightDefinition
    private var entity: HAEntity? { container.entityStore.entity(id: definition.id) }
    let ambience: LightAmbience

    var body: some View {
        let state = LightState(entity: entity)
        let feedback = lightingFeedback(container.lightingCommands.statuses[definition.id], fallback: state.label, busy: container.lightingCommands.intentions[definition.id] != nil)
        Button {
            container.lightingCommands.toggle(entityID: definition.id)
        } label: {
            LightSurface(state: state, ambience: ambience, contentPadding: 0) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        ViewThatFits(in: .vertical) {
                            tileContent(state: state, feedback: feedback)
                            ScrollView(.vertical) {
                                tileContent(state: state, feedback: feedback)
                            }
                        }
                        .padding(6)
                    }
            }
        }
        .buttonStyle(.plain)
        .disabled(container.entityStore.syncState != .synchronized || (state != .on && state != .off))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(definition.name)
        .accessibilityValue("\(state.label), \(feedback)")
        .accessibilityHint(state == .on ? "Éteindre" : "Allumer")
    }

    private func tileContent(state: LightState, feedback: String) -> some View {
        VStack(spacing: 3) {
            ConfirmedLightSymbol(state: state, tint: ambience.color(for: colorScheme))
            Text(definition.name)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(feedback)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ConfirmedLightSymbol: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedState: LightState?
    let state: LightState
    let tint: Color

    var body: some View {
        let displayed = displayedState ?? state
        Image(systemName: displayed.symbol)
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(displayed == .on ? tint : .secondary)
            .contentTransition(.symbolEffect(.replace))
            .onChange(of: state) { oldState, newState in
                let isToggle = (oldState == .off && newState == .on)
                    || (oldState == .on && newState == .off)
                var transaction = Transaction(animation: isToggle && !reduceMotion ? .easeInOut(duration: 0.3) : nil)
                transaction.disablesAnimations = !isToggle || reduceMotion
                withTransaction(transaction) {
                    displayedState = newState
                }
            }
    }
}

private struct HorizontalLightCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDragging = false
    @State private var draggedBrightness = Double(LightingBrightness.minimumValue)
    let definition: LightDefinition
    private var entity: HAEntity? { container.entityStore.entity(id: definition.id) }

    private var realBrightness: Double? { LightingBrightness.value(entity: entity) }
    private var displayedBrightness: Double? {
        if isDragging { return draggedBrightness }
        if let desired = container.lightingCommands.intentions[definition.id]?.brightness { return Double(desired) }
        return realBrightness
    }
    private var percentage: Int? { displayedBrightness.map { LightingBrightness.percentage(Double(LightingBrightness.commandValue($0))) } }
    private var canAdjustBrightness: Bool {
        guard let entity, ["on", "off"].contains(entity.state), realBrightness != nil else { return false }
        return HALightCapabilities(entity: entity).supportsBrightness && container.entityStore.syncState == .synchronized
    }

    var body: some View {
        let state = LightState(entity: entity)
        let tint = LightAmbience.lamps.color(for: colorScheme)
        let feedback = lightingFeedback(container.lightingCommands.statuses[definition.id], fallback: state.label, busy: container.lightingCommands.intentions[definition.id] != nil)
        LightSurface(state: state, ambience: .lamps) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Button {
                        isDragging = false
                        container.lightingCommands.toggle(entityID: definition.id)
                    } label: {
                        Image(systemName: state.symbol)
                            .font(.title3)
                            .foregroundStyle(state == .on ? tint : .secondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(container.entityStore.syncState != .synchronized || (state != .on && state != .off))
                    .accessibilityLabel("\(state == .on ? "Éteindre" : "Allumer") \(definition.name)")
                    .accessibilityValue(feedback)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(definition.name).font(.headline)
                        Text(feedback).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Text(percentage.map { "\($0) %" } ?? "—")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { Double(percentage ?? 1) },
                    set: { value in
                        guard canAdjustBrightness else { return }
                        let brightness = LightingBrightness.commandValue(percentage: value)
                        draggedBrightness = Double(brightness)
                        container.lightingCommands.scheduleBrightness(entityID: definition.id, brightness: brightness)
                    }
                ), in: 1...100, step: 1) { editing in
                    if editing {
                        draggedBrightness = Double(LightingBrightness.commandValue(displayedBrightness ?? Double(LightingBrightness.minimumValue)))
                        isDragging = true
                    } else if isDragging {
                        isDragging = false
                        guard canAdjustBrightness else { return }
                        container.lightingCommands.flushBrightness(entityID: definition.id, brightness: LightingBrightness.commandValue(draggedBrightness))
                    }
                }
                .tint(state == .on ? tint : Color.secondary)
                .disabled(!canAdjustBrightness)
                .frame(height: 8)
                .accessibilityLabel("Intensité de \(definition.name)")
                .accessibilityValue(percentage.map { "\($0) pour cent" } ?? "Inconnue")
            }
        }
        .onChange(of: entity?.state) { _, newState in
            if newState != "on" && newState != "off" {
                isDragging = false
                container.lightingCommands.cancelScheduledBrightness(entityID: definition.id)
            }
        }
        .onDisappear {
            if isDragging, canAdjustBrightness {
                container.lightingCommands.flushBrightness(entityID: definition.id, brightness: LightingBrightness.commandValue(draggedBrightness))
            }
            isDragging = false
        }
        .accessibilityElement(children: .contain)
    }
}

#Preview("Lumières clair") {
    AppBackground { LightsOverviewView() }
        .environment(AppContainer())
        .preferredColorScheme(.light)
}

#Preview("Lumières sombre") {
    AppBackground { LightsOverviewView() }
        .environment(AppContainer())
        .preferredColorScheme(.dark)
}
