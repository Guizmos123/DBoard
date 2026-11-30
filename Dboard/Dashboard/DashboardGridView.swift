import SwiftUI

/// Read-only compatibility presentation for saved Climate/Energy cards.
/// Layout and entities are preserved; no editor or layout mutation remains.
struct DashboardGridView: View {
    let sections: [DashboardSection]
    @State private var collapsedSections: [String: Bool] = [:]

    var body: some View {
        GeometryReader { proxy in
            List {
                ForEach(sections.sorted { $0.order < $1.order }) { section in
                    Section {
                        if !(collapsedSections[section.id] ?? section.isCollapsed) {
                            SavedDashboardSectionCards(cards: section.cards, width: max(1, proxy.size.width - 32))
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    } header: {
                        Button {
                            collapsedSections[section.id] = !(collapsedSections[section.id] ?? section.isCollapsed)
                        } label: {
                            HStack {
                                Text(section.title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: "chevron.down")
                                    .rotationEffect(.degrees((collapsedSections[section.id] ?? section.isCollapsed) ? -90 : 0))
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .textCase(nil)
                        .accessibilityValue((collapsedSections[section.id] ?? section.isCollapsed) ? "Repliée" : "Dépliée")
                        .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .listStyle(.plain)
            .listSectionSpacing(.custom(12))
            .listRowSpacing(0)
            .scrollContentBackground(.hidden)
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .contentMargins(.vertical, 12, for: .scrollContent)
        }
    }

}

/// Configuration/layout only. Live entity reads belong to ObservedDashboardCard.
private struct SavedDashboardSectionCards: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let cards: [CardConfiguration]
    let width: CGFloat
    @State private var placementCache = DashboardPlacementCache()

    private var cardsByID: [UUID: CardConfiguration] {
        // Invalid duplicate IDs retain the layout engine's existing empty-layout behaviour.
        Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @ViewBuilder var body: some View {
        if cards.isEmpty {
            ContentUnavailableView("Section vide", systemImage: "rectangle.grid.3x2",
                description: Text("Aucune carte configurée."))
                .frame(maxWidth: .infinity)
        } else if dynamicTypeSize.isAccessibilitySize {
            LazyVStack(spacing: 12) {
                ForEach(cards) { card in
                    ObservedDashboardCard(configuration: card)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: card.size.rowSpan == 1 ? 220 : (card.size.rowSpan == 2 ? 300 : 380))
                        .clipShape(.rect(cornerRadius: LayoutTokens.cardRadius))
                }
            }
            .accessibilityElement(children: .contain)
        } else {
            let placements = placementCache.placements(
                for: cards.map { DashboardLayoutItem(id: $0.id, size: $0.size) },
                metrics: DashboardLayoutMetrics(availableWidth: Double(width), spacing: 12, rowHeight: 112)
            )
            let indexedCards = cardsByID
            ZStack(alignment: .topLeading) {
                ForEach(placements) { placement in
                    if let card = indexedCards[placement.id] {
                        ObservedDashboardCard(configuration: card)
                            .frame(width: CGFloat(placement.frame.width), height: CGFloat(placement.frame.height))
                            .clipShape(.rect(cornerRadius: LayoutTokens.cardRadius))
                            .offset(x: CGFloat(placement.frame.x), y: CGFloat(placement.frame.y))
                    }
                }
            }
            .frame(width: width, height: CGFloat(placements.map(\.frame.maxY).max() ?? 0), alignment: .topLeading)
            .accessibilityElement(children: .contain)
        }
    }
}

/// Missing IDs remain observed, so a later arrival updates only this card.
private struct ObservedDashboardCard: View {
    @Environment(AppContainer.self) private var container
    let configuration: CardConfiguration

    var body: some View {
        SavedDashboardCardView(
            configuration: configuration,
            entity: configuration.entityIDs.first.flatMap { container.entityStore.entity(id: $0) }
        )
    }
}

private struct SavedDashboardCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    let configuration: CardConfiguration
    var entity: HAEntity? = nil
    var shadowStyle: DboardCardShadowStyle?

    var body: some View {
        CardSurface(state: .active, accent: semanticColor, shadowStyle: shadowStyle) {
            if configuration.size.columnSpan == 1 {
                compactContent
            } else {
                regularContent
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Carte, \(title), \(value)")
    }

    private var compactContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsIcon {
                DboardIconView(
                    icon: icon, semanticColor: semanticColor, state: .active,
                    accessibilityLabel: title
                )
            }
            if showsTitle {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
            }
            if showsDetails {
                Text(value)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private var regularContent: some View {
        Group {
            if configuration.size.rowSpan == 1 {
                HStack(spacing: 12) {
                    if showsIcon {
                        DboardIconView(
                            icon: icon, semanticColor: semanticColor, state: .active,
                            accessibilityLabel: title
                        )
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if showsTitle { Text(title).font(.headline).lineLimit(1) }
                        if showsDetails {
                            Text(value)
                                .font(.title3.bold())
                                .foregroundStyle(semanticColor.color(for: colorScheme))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if showsIcon || showsTitle {
                        HStack(spacing: 12) {
                            if showsIcon {
                                DboardIconView(
                                    icon: icon, semanticColor: semanticColor, state: .active,
                                    accessibilityLabel: title
                                )
                            }
                            if showsTitle { Text(title).font(.headline) }
                            Spacer(minLength: 0)
                        }
                    }
                    if showsDetails {
                        Text(value)
                            .font(.system(.title, design: .rounded, weight: .bold))
                            .foregroundStyle(semanticColor.color(for: colorScheme))
                            .lineLimit(2)
                            .minimumScaleFactor(0.72)
                        if configuration.type == .chart,
                           configuration.presentationOptions["fixture"] == "true" {
                            fictitiousChart
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private var fictitiousChart: some View {
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: 6) {
                ForEach([0.35, 0.62, 0.48, 0.82, 0.70, 1.0], id: \.self) { value in
                    Capsule()
                        .fill(semanticColor.color(for: colorScheme).opacity(0.72))
                        .frame(
                            maxWidth: .infinity,
                            maxHeight: proxy.size.height * value
                        )
                }
            }
        }
        .accessibilityLabel("Graphique fictif")
    }

    private var title: String {
        configuration.customTitle ?? entity?.friendlyName ?? configuration.type.defaultTitle
    }

    private var icon: DboardIcon {
        configuration.customIcon ?? configuration.type.defaultIcon
    }

    private var semanticColor: SemanticColor {
        return switch configuration.type {
        case .light: .lighting
        case .alarm, .binarySensor: .secure
        case .energy: .electricity
        case .solar: .solar
        case .sensor, .gauge: .climate
        case .switchControl, .sceneScript, .summary, .chart: .neutral
        }
    }

    private var showsTitle: Bool { presentationOption("showsTitle") }
    private var showsIcon: Bool { presentationOption("showsIcon") }
    private var showsDetails: Bool { presentationOption("showsDetails") }

    private func presentationOption(_ option: String) -> Bool {
        configuration.presentationOptions[option].flatMap(Bool.init) ?? true
    }

    private var value: String {
        if configuration.entityIDs.isEmpty, configuration.presentationOptions["fixture"] != "true" {
            return configurationPrompt
        }
        if configuration.presentationOptions["fixture"] != "true" {
            return entity == nil ? "Entité introuvable" : "Équipement associé"
        }
        return switch configuration.type {
        case .light: "Allumée"
        case .switchControl: "Activée"
        case .sensor: "21,4 °C"
        case .binarySensor: "Fermée"
        case .alarm: "Désarmée"
        case .sceneScript: "Mode TV"
        case .chart: "24 heures"
        case .energy: "2,4 kW"
        case .solar: "1,8 kW"
        case .gauge: "68 %"
        case .summary: "Maison calme"
        }
    }

    private var detail: String {
        if configuration.entityIDs.isEmpty, configuration.presentationOptions["fixture"] != "true" {
            return "Configuration requise"
        }
        if configuration.presentationOptions["fixture"] != "true" {
            guard let entity else { return "La référence enregistrée pourra être remplacée." }
            return entity.availability == .available ? entity.state : "Équipement indisponible"
        }
        return switch configuration.type {
        case .light: "État fictif d’un éclairage"
        case .switchControl: "État fictif d’un interrupteur"
        case .sensor: "Mesure fictive d’un capteur"
        case .binarySensor: "État binaire fictif"
        case .alarm: "État fictif de l’alarme"
        case .sceneScript: "Action de démonstration"
        case .chart: "Données de démonstration"
        case .energy: "Consommation instantanée fictive"
        case .solar: "Production solaire fictive"
        case .gauge: "Niveau fictif"
        case .summary: "Résumé de démonstration sans données personnelles"
        }
    }

    private var configurationPrompt: String {
        switch configuration.type {
        case .light: "Choisir une lumière"
        case .switchControl: "Choisir un interrupteur"
        case .sensor, .binarySensor, .chart, .gauge: "Sélectionner un capteur"
        case .alarm: "Choisir une alarme"
        case .sceneScript: "Choisir une scène ou un script"
        case .energy, .solar, .summary: "Configurer cette carte"
        }
    }
}

extension DashboardCardType {
    var defaultTitle: String {
        switch self {
        case .light: "Lumières"
        case .switchControl: "Interrupteur"
        case .sensor: "Capteur"
        case .binarySensor: "Capteur binaire"
        case .alarm: "Alarme"
        case .sceneScript: "Scène / Script"
        case .chart: "Graphique"
        case .energy: "Énergie"
        case .solar: "Solaire"
        case .gauge: "Jauge"
        case .summary: "Résumé"
        }
    }

    var defaultIcon: DboardIcon {
        switch self {
        case .light: .system("lightbulb.fill")
        case .switchControl: .system("powerplug.fill")
        case .sensor: .system("sensor.fill")
        case .binarySensor: .system("rectangle.and.hand.point.up.left.fill")
        case .alarm: .system("shield.checkered")
        case .sceneScript: .system("play.rectangle.fill")
        case .chart: .system("chart.xyaxis.line")
        case .energy: .system("bolt.fill")
        case .solar: .material("solar-power-variant")
        case .gauge: .system("gauge.with.dots.needle.50percent")
        case .summary: .system("house.fill")
        }
    }
}
