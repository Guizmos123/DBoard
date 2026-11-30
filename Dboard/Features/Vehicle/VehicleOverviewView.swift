import SwiftUI
import UIKit

struct VehicleOverviewView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let vehicle = VehicleSnapshot(store: container.entityStore)
        List {
            Section {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Votre véhicule électrique").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: vehicle.status.symbol)
                            .font(.title2).foregroundStyle(vehicle.status.color)
                    }
                    Label(vehicle.status.label, systemImage: "bolt.car.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(vehicle.status.color)
                    VehicleIllustration()
                        .frame(maxWidth: .infinity)
                        .frame(height: 180)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 24) {
                            heroMetric("Batterie", value: vehicle.measurement("batterie"), color: vehicle.status.color)
                            Spacer(minLength: 0)
                            heroMetric("Autonomie", value: vehicle.measurement("autonomie_de_la_batterie"), color: .primary)
                        }
                        VStack(alignment: .leading, spacing: 18) {
                            heroMetric("Batterie", value: vehicle.measurement("batterie"), color: vehicle.status.color)
                            heroMetric("Autonomie", value: vehicle.measurement("autonomie_de_la_batterie"), color: .primary)
                        }
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular.tint(vehicle.status.tint?.opacity(0.18)), in: .rect(cornerRadius: 28))
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } header: {
                Text("Mégane E-Tech")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .textCase(nil)
            }

            informationCard("Recharge", symbol: "bolt.fill") {
                information("Branchée", value: vehicle.plugged.map { $0 ? "Oui" : "Non" } ?? "—", symbol: "powerplug.fill")
                information("En charge", value: vehicle.charging.map { $0 ? "Oui" : "Non" } ?? "—", symbol: "bolt.fill")
                information("Mode de charge", value: vehicle.mode, symbol: "clock")
                information("Charge restante", value: vehicle.measurement("temps_de_charge_restant", allowsText: true), symbol: "hourglass")
            }
            informationCard("Véhicule", symbol: "car.side.fill") {
                information("Kilométrage", value: vehicle.measurement("kilometrage"), symbol: "speedometer")
                information("Température extérieure", value: vehicle.measurement("temperature_exterieure"), symbol: "thermometer.medium")
                information("Km du jour", value: vehicle.measurement("km_jour"), symbol: "road.lanes")
                VStack(alignment: .leading, spacing: 6) {
                    Label("Donnée la plus ancienne", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let date = vehicle.oldestUpdate {
                        Text(date, style: .relative).font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    } else { Text("—").font(.subheadline.weight(.semibold)) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            if vehicle.hasUnrecognizedStatus {
                VStack(alignment: .leading, spacing: 5) {
                    Text("États transmis par Home Assistant").font(.caption.weight(.semibold))
                    Text("Charge : \(vehicle.raw("etat_de_charge") ?? "—") · Branchement : \(vehicle.raw("etat_du_branchement") ?? "—")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(.custom(12))
        .listRowSpacing(0)
        .scrollContentBackground(.hidden)
        .contentMargins(.vertical, 16, for: .scrollContent)
    }

    private func heroMetric(_ title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value)
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .foregroundStyle(color).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func informationCard<Content: View>(
        _ title: String, symbol: String, @ViewBuilder content: () -> Content
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: 16, alignment: .topLeading),
                        count: dynamicTypeSize.isAccessibilitySize ? 1 : 2
                    ),
                    alignment: .leading,
                    spacing: 16
                ) {
                    content()
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } header: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
    }

    private func information(_ title: String, value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct VehicleIllustration: View {
    @MainActor private static let image: UIImage? = UIImage(named: "Megane")
        ?? UIImage(named: "Megane.PNG")
        ?? Bundle.main.url(forResource: "Megane", withExtension: "PNG").flatMap { UIImage(contentsOfFile: $0.path) }

    var body: some View {
        if let image = Self.image {
            Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("Mégane E-Tech")
        } else {
            VStack(spacing: 10) {
                Image(systemName: "car.side.fill").font(.system(size: 82, weight: .light)).foregroundStyle(.secondary)
                Text("Visuel Mégane non disponible").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// Shared read-only presentation snapshot for the vehicle page and home slideshow.
struct VehicleSnapshot {
    private let entities: [String: HAEntity]
    private static let suffixes = [
        "batterie", "autonomie_de_la_batterie", "temps_de_charge_restant", "kilometrage",
        "temperature_exterieure", "etat_de_charge", "etat_du_branchement", "charging_mode", "km_jour"
    ]

    @MainActor init(store: HAEntityStore) {
        var entities: [String: HAEntity] = [:]
        for suffix in Self.suffixes {
            entities[suffix] = store.entity(id: "sensor.megane_" + suffix)
        }
        self.entities = entities
    }

    func raw(_ suffix: String) -> String? {
        guard let entity = entities[suffix], entity.availability == .available else { return nil }
        let value = entity.state.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !["", "unknown", "unavailable", "none", "null"].contains(value.lowercased()) else { return nil }
        return value
    }

    private func normalized(_ suffix: String) -> String? {
        raw(suffix)?.lowercased().replacingOccurrences(of: " ", with: "_")
    }

    func measurement(_ suffix: String, allowsText: Bool = false) -> String {
        guard let raw = raw(suffix) else { return "—" }
        guard let value = Double(raw) else { return allowsText ? raw : "—" }
        guard value.isFinite else { return "—" }
        let unit = entities[suffix]?.unitOfMeasurement?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.formatted(.number.precision(.fractionLength(0...1))) + (unit.isEmpty ? "" : " " + unit)
    }

    var plugged: Bool? {
        switch normalized("etat_du_branchement") {
        case "plugged", "plugged_in", "connected", "on", "true": true
        case "unplugged", "disconnected", "off", "false": false
        default: nil
        }
    }

    var charging: Bool? {
        switch normalized("etat_de_charge") {
        case "charging", "charge_in_progress", "en_charge": true
        case "not_charging", "not_in_charge", "charge_ended", "completed", "waiting_for_a_planned_charge", "waiting_for_a_current_charge": false
        default: nil
        }
    }

    var mode: String {
        switch normalized("charging_mode") {
        case "always", "immediate", "immediat", "instant": "Immédiat"
        case "delayed", "differe": "Différé"
        case "scheduled", "schedule", "programme": "Programmé"
        default: raw("charging_mode") ?? "—"
        }
    }

    var hasUnrecognizedStatus: Bool { plugged == nil || charging == nil }
    var oldestUpdate: Date? { entities.values.compactMap(\.lastUpdated).min() }

    var status: (label: String, symbol: String, color: Color, tint: Color?) {
        let state = normalized("etat_de_charge")
        if ["error", "fault", "charge_error"].contains(state ?? "") {
            return ("Erreur", "exclamationmark.triangle.fill", .red, .red)
        }
        if charging == true {
            if plugged == false { return ("Statut à vérifier", "questionmark.circle", .secondary, nil) }
            return ("En charge", "bolt.fill", .cyan, .cyan)
        }
        if ["waiting", "pending", "waiting_for_a_planned_charge", "waiting_for_a_current_charge"].contains(state ?? "") {
            return ("En attente", "clock.fill", .orange, .orange)
        }
        if ["charge_ended", "completed"].contains(state ?? ""), plugged != false {
            return ("Charge terminée", "checkmark.circle.fill", .green, .green)
        }
        if charging == false, plugged == true,
           ["delayed", "differe", "scheduled", "schedule", "programme"].contains(normalized("charging_mode") ?? "") {
            return ("En attente", "clock.fill", .orange, .orange)
        }
        if plugged == true { return ("Branchée", "powerplug.fill", .green, .green) }
        if plugged == false { return ("Débranchée", "powerplug", .secondary, nil) }
        return ("Statut indisponible", "questionmark.circle", .secondary, nil)
    }
}
