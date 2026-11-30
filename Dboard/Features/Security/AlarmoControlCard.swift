import SwiftUI

struct AlarmoControlCard: View {
    @Environment(AppContainer.self) private var container
    @State private var summaries = HomeOverviewStore()
    @State private var pending: HACommand?
    @State private var pinRequest: SecurityAlarmPINRequest?
    @State private var isExecuting = false
    @State private var message: String?
    let entityID: String

    init(entityID: String = "alarm_control_panel.alarmo") {
        self.entityID = entityID
    }
    private var entity: HAEntity? { container.entityStore.entity(id: entityID) }
    private func codeRequirement(_ command: HACommand) -> HAAlarmCodeRequirement {
        HAAlarmCodeRequirement.resolve(command, entity: entity)
    }
    private var pinConfiguration: SecurityAlarmPINConfiguration { .init(entity: entity) }
    private var busy: Bool { isExecuting || container.commandClient.isInProgress(entityID: entityID) }
    private var canControl: Bool {
        container.homeAssistantClient.state == .connected
            && entity?.availability == .available && !busy
    }
    private func allows(_ command: HACommand) -> Bool {
        guard canControl, let entity else { return false }
        let features = entity.attributes["supported_features"]?.intValue ?? 0
        switch command {
        case .alarmArmHome: return entity.state == "disarmed" && features & 1 != 0
        case .alarmArmNight: return entity.state == "disarmed" && features & 4 != 0
        case .alarmDisarm: return ["armed_home", "armed_night", "armed_away", "triggered", "pending"].contains(entity.state)
        default: return false
        }
    }

    var body: some View {
        let entity = self.entity
        let features = entity?.attributes["supported_features"]?.intValue ?? 0
        let summary = summaries.alarm(entityID: entityID, entities: entity.map { [entityID: $0] } ?? [:])
        let armed = ["armed_home", "armed_away", "armed_night"].contains(summary.state)
        let color: Color = armed ? .green : summary.level == .critical ? .red : summary.level == .attention ? .orange : .gray
        SecuritySurface(tint: armed || summary.level == .critical || summary.level == .attention ? color : nil) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled").foregroundStyle(color).accessibilityHidden(true)
                    Text("Alarme maison").font(.headline)
                    Spacer(minLength: 0)
                    Text(container.homeAssistantClient.state == .connected ? "Alarmo" : "Hors connexion")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(spacing: 8) {
                    Image(systemName: summary.level == .critical ? "exclamationmark.shield.fill" : armed ? "lock.shield.fill" : summary.level == .unknown ? "exclamationmark.triangle.fill" : "shield.slash")
                        .font(.system(size: 52, weight: .medium)).foregroundStyle(color).accessibilityHidden(true)
                    Text(label(summary)).font(.title2.bold())
                        .foregroundStyle(summary.state == "disarmed" ? Color.primary : color)
                    if summary.state != "disarmed" {
                        Text(summary.level == .unknown ? "État Home Assistant indisponible" : "État confirmé par Home Assistant")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 6)
                Divider()
                if summary.state == "disarmed" {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { modes(features: features, state: summary.state) }
                        VStack(alignment: .leading, spacing: 12) { modes(features: features, state: summary.state) }
                    }
                }
                if ["armed_home", "armed_night", "armed_away", "triggered", "pending"].contains(summary.state) {
                    action("Désarmer", symbol: "lock.open.fill", command: .alarmDisarm(entityID: entityID), role: .destructive)
                }
                if busy { ProgressView("Commande en cours · attente Home Assistant").font(.caption) }
                if container.homeAssistantClient.state != .connected {
                    Text("Home Assistant déconnecté · commandes indisponibles").font(.caption).foregroundStyle(.secondary)
                }
                if let message { Text(message).font(.footnote) }
            }
        }
        .onChange(of: container.commandClient.statuses[entityID]) { _, status in
            if let status { message = status.description }
        }
        .sheet(item: $pinRequest) { request in
            SecurityAlarmPINView(
                mode: request.command == .alarmArmHome(entityID: entityID) ? "Domicile" : request.command == .alarmArmNight(entityID: entityID) ? "Nuit" : "Désarmer",
                numeric: request.configuration.codeFormat?.stringValue == "number",
                enabled: allows(request.command),
                configurationMatches: pinConfiguration == request.configuration
            ) { code, completion in
                execute(request.command, code: code, configuration: request.configuration, completion: completion)
            }
        }
        .confirmationDialog("Confirmer la commande Alarmo", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible) {
            if let pending {
                Button("Confirmer", role: pending == .alarmDisarm(entityID: entityID) ? .destructive : nil) { execute(pending) }
                    .disabled(!allows(pending))
                Button("Annuler", role: .cancel) { self.pending = nil }
            }
        }
    }

    @ViewBuilder private func modes(features: Int, state: String) -> some View {
        if state == "armed_home" {
            Label("Domicile · Actif", systemImage: "house.fill").foregroundStyle(.green).font(.subheadline.bold())
        } else if features & 1 != 0 {
            action("Domicile", symbol: "house.fill", command: .alarmArmHome(entityID: entityID))
        }
        if state == "armed_away" {
            Label("Absence · Actif", systemImage: "figure.walk").foregroundStyle(.green).font(.subheadline.bold())
        }
        if state == "armed_night" {
            Label("Nuit · Actif", systemImage: "moon.fill").foregroundStyle(.green).font(.subheadline.bold())
        } else if features & 4 != 0 {
            action("Nuit", symbol: "moon.fill", command: .alarmArmNight(entityID: entityID))
        }
    }

    private func action(_ title: String, symbol: String, command: HACommand, role: ButtonRole? = nil) -> some View {
        Button(role: role) {
            guard allows(command) else { return }
            switch codeRequirement(command) {
            case .required: pinRequest = SecurityAlarmPINRequest(command: command, configuration: pinConfiguration)
            case .notRequired: pending = command
            case .undetermined: message = "Exigence de code inconnue : attributs Alarmo insuffisants ou incohérents. Aucune commande envoyée."
            }
        } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .padding(.horizontal, 12)
                .background((role == .destructive ? Color.red : Color.primary).opacity(0.07), in: .rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .foregroundStyle(role == .destructive ? Color.red : Color.primary)
        .disabled(!allows(command))
        .opacity(allows(command) ? 1 : 0.45)
    }

    private func execute(
        _ command: HACommand, code: HAAlarmCode? = nil,
        configuration: SecurityAlarmPINConfiguration? = nil,
        completion: (@MainActor (HACommandStatus) -> Void)? = nil
    ) {
        if let configuration, configuration != pinConfiguration {
            code?.clear()
            message = "La configuration Alarmo a changé. Relancez la commande."
            completion?(.failed(action: "Alarmo", message: message ?? "Commande Alarmo indisponible."))
            return
        }
        pending = nil
        guard allows(command) else {
            code?.clear(); message = "Commande indisponible pour l’état actuel."
            completion?(.failed(action: "Alarmo", message: message ?? "Commande Alarmo indisponible."))
            return
        }
        switch codeRequirement(command) {
        case .required:
            if code == nil {
                pinRequest = SecurityAlarmPINRequest(command: command, configuration: pinConfiguration)
                return
            }
        case .notRequired: code?.clear()
        case .undetermined:
            code?.clear()
            message = "Exigence de code inconnue : attributs Alarmo insuffisants ou incohérents. Aucune commande envoyée."
            completion?(.failed(action: "Alarmo", message: message ?? "Commande Alarmo indisponible."))
            return
        }
        isExecuting = true
        message = nil
        Task { @MainActor in
            if let configuration, configuration != pinConfiguration {
                code?.clear()
                message = "La configuration Alarmo a changé. Aucune commande envoyée."
                isExecuting = false
                completion?(.failed(action: "Alarmo", message: message ?? "Commande Alarmo indisponible."))
                return
            }
            let status = await container.commandClient.execute(command, alarmCode: code)
            // The final HA transition may already have arrived after the first arming result.
            var feedbackStatus = status
            if case .accepted = status, let latest = container.commandClient.statuses[entityID] {
                feedbackStatus = latest
            }
            message = feedbackStatus.description
            isExecuting = false
            completion?(feedbackStatus)
        }
    }

    private func label(_ summary: HomeAlarmSummary) -> String {
        switch summary.state {
        case "armed_home": "Armée · Domicile"
        case "armed_away": "Armée · Absence"
        case "armed_night": "Armée · Nuit"
        default: summary.label
        }
    }
}

private struct SecurityAlarmPINConfiguration: Equatable {
    let state: String?
    let availability: HAEntityAvailability?
    let codeFormat: JSONValue?
    let armRequired: JSONValue?
    let features: JSONValue?

    init(entity: HAEntity?) {
        state = entity?.state
        availability = entity?.availability
        codeFormat = entity?.attributes["code_format"]
        armRequired = entity?.attributes["code_arm_required"]
        features = entity?.attributes["supported_features"]
    }
}

private struct SecurityAlarmPINRequest: Identifiable {
    let id = UUID()
    let command: HACommand
    let configuration: SecurityAlarmPINConfiguration
}

private struct SecurityAlarmPINView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var submitted = false
    @State private var feedback: String?
    @State private var isVisible = true
    let mode: String
    let numeric: Bool
    let enabled: Bool
    let configurationMatches: Bool
    let confirm: (HAAlarmCode, @escaping @MainActor (HACommandStatus) -> Void) -> Void

    private var valid: Bool {
        !pin.isEmpty && (!numeric || pin.utf8.allSatisfy { (48...57).contains($0) })
    }
    private var canSubmit: Bool { valid && enabled && configurationMatches && !submitted }

    var body: some View {
        DboardSheetContainer(title: "Confirmer Alarmo") {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 8) {
                        Image(systemName: "lock.shield.fill").font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
                        Text(mode).font(.title2.bold())
                        Text("Saisissez votre code pour confirmer").font(.subheadline).foregroundStyle(.secondary)
                    }
                    if numeric {
                        GeometryReader { geometry in
                            ScrollView(.horizontal) {
                                HStack(spacing: 8) {
                                    ForEach(0..<pin.count, id: \.self) { _ in
                                        Circle().fill(Color.primary).frame(width: 8, height: 8)
                                    }
                                }
                                .frame(minWidth: geometry.size.width, minHeight: 44)
                                .overlay {
                                    if pin.isEmpty { Text("Code PIN").font(.title3).foregroundStyle(.secondary) }
                                }
                            }
                            .defaultScrollAnchor(.center).scrollIndicators(.hidden)
                        }
                        .frame(height: 44)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Code PIN, \(pin.count) chiffre(s) saisi(s)")
                        .privacySensitive()
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(72), spacing: 12), count: 3), spacing: 12) {
                            ForEach(1...9, id: \.self) { digit in key(digit) }
                            Color.clear.frame(width: 72, height: 72).accessibilityHidden(true)
                            key(0)
                            Button {
                                if !pin.isEmpty { pin.removeLast() }
                            } label: {
                                Image(systemName: "delete.left").font(.title2)
                                    .frame(width: 72, height: 72)
                                    .glassEffect(.regular.interactive(), in: .circle)
                            }
                            .buttonStyle(.plain).contentShape(.circle)
                            .accessibilityLabel("Effacer le dernier chiffre")
                            .disabled(pin.isEmpty || submitted || !configurationMatches)
                        }
                    } else {
                        SecureField("Code", text: $pin)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                            .disabled(submitted || !configurationMatches)
                    }
                    if let feedback {
                        Text(feedback).font(.footnote).foregroundStyle(.secondary)
                    }
                    if submitted { ProgressView("Vérification auprès d’Alarmo…").font(.caption) }
                    if !configurationMatches {
                        Text("La configuration Alarmo a changé. Fermez cette fenêtre et relancez la commande.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if !enabled && !submitted {
                        Text("Commande indisponible dans l’état actuel de Home Assistant.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(mode == "Désarmer" ? "Désarmer l’alarme" : "Activer l’alarme") {
                        guard canSubmit else { return }
                        submitted = true
                        let code = HAAlarmCode(pin)
                        pin = ""
                        feedback = nil
                        confirm(code) { status in
                            pin = ""
                            submitted = false
                            guard isVisible else { return }
                            if HAAlarmoFeedback.allowsCodeRetry(status) {
                                feedback = status.description
                            } else { dismiss() }
                        }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!canSubmit)
                }
                .frame(maxWidth: 400).frame(maxWidth: .infinity).padding(24)
            }
        }
        .presentationDetents([.large])
        .onChange(of: configurationMatches) { _, matches in if !matches { pin = "" } }
        .onAppear { isVisible = true }
        .onDisappear { pin = ""; isVisible = false }
    }

    private func key(_ digit: Int) -> some View {
        Button { pin.append(String(digit)) } label: {
            Text(String(digit)).font(.title2.weight(.medium))
                .minimumScaleFactor(0.5).lineLimit(1)
                .frame(width: 72, height: 72)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain).contentShape(.circle)
        .disabled(submitted || !configurationMatches)
    }
}
