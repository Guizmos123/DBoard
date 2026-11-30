import Foundation
import Testing
@testable import Dboard

@MainActor
struct ActivityCenterTests {
    @Test func identifiersAreStableCodableValues() throws {
        let identifier = ActivityIdentifier(rawValue: "alert.front-door")
        let data = try JSONEncoder().encode(identifier)
        #expect(try JSONDecoder().decode(ActivityIdentifier.self, from: data) == identifier)
    }

    @Test func receivingItemsDeduplicatesByStableIdentifierAndKeepsLatestValue() {
        let store = ActivityCenterStore()
        let first = item("same", .alert, date: 10, title: "Ancien")
        let latest = item("same", .alert, date: 20, title: "Récent")
        store.receive([first, item("other", .update, date: 15), latest])
        #expect(store.items.count == 2)
        #expect(store.items.map(\.id.rawValue) == ["same", "other"])
        #expect(store.item(id: first.id)?.title == "Récent")
    }

    @Test func filtersAndCountersDoNotMarkItemsRead() {
        let store = ActivityCenterStore(state: .ready, items: [
            item("alert", .alert, date: 30),
            item("update", .update, date: 20),
            item("agenda", .agenda, date: 40)
        ])
        #expect(store.count(for: .alert) == 1)
        #expect(store.count(for: .update) == 1)
        #expect(store.count(for: .agenda) == 1)
        #expect(store.filtered(by: nil).count == 3)
        #expect(store.filtered(by: .update).map(\.id.rawValue) == ["update"])
        #expect(store.items.allSatisfy { $0.readState == .unread })
    }

    @Test func allSortsPriorityAlertsThenOtherAlertsUpdatesAndAgendaStably() {
        let normalA = item("normal-a", .alert, date: 10, priority: .normal)
        let normalB = item("normal-b", .alert, date: 10, priority: .normal)
        let store = ActivityCenterStore(state: .ready, items: [
            item("agenda", .agenda, date: 1), normalA,
            item("update", .update, date: 100), normalB,
            item("critical", .alert, date: 5, priority: .critical),
            item("high", .alert, date: 6, priority: .high)
        ])
        #expect(store.filtered(by: nil).map(\.id.rawValue) == [
            "critical", "high", "normal-a", "normal-b", "update", "agenda"
        ])
    }

    @Test func agendaSortsChronologically() {
        let store = ActivityCenterStore(state: .ready, items: [
            item("third", .agenda, date: 30),
            item("first", .agenda, date: 10),
            item("second", .agenda, date: 20)
        ])
        #expect(store.filtered(by: .agenda).map(\.id.rawValue) == ["first", "second", "third"])
    }

    @Test func readingOccursOnlyAfterExplicitDetailPresentationSignal() {
        let activity = item("detail", .alert, date: 10)
        let store = ActivityCenterStore(state: .ready, items: [activity])
        _ = store.filtered(by: nil)
        _ = store.filtered(by: .alert)
        #expect(store.item(id: activity.id)?.readState == .unread)
        store.markRead(id: activity.id)
        #expect(store.item(id: activity.id)?.readState == .read)
    }

    @Test func readAndResolutionAreIndependentAndBadgePolicyExcludesAgendaAndResolved() {
        let suite = "DboardTests.Activity.\(UUID().uuidString)"; let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferencesStore = ActivityCenterPreferencesStore(defaults: defaults)
        var preferences = preferencesStore.preferences; preferences.badgeMode = .active; preferencesStore.preferences = preferences
        let store = ActivityCenterStore(state: .ready, items: [
            item("read-alert", .alert, date: 10, read: .read),
            item("resolved-alert", .alert, date: 9, resolution: .resolved),
            item("update", .update, date: 8),
            item("agenda", .agenda, date: 7)
        ], defaults: defaults, preferencesStore: preferencesStore)
        #expect(store.attentionCount == 2)
        #expect(store.count(for: .alert) == 1)
        #expect(store.item(id: .init(rawValue: "read-alert"))?.readState == .read)
        #expect(store.item(id: .init(rawValue: "read-alert"))?.resolutionState == .active)
    }

    @Test func defaultStoreContainsNoPreviewFixtures() {
        let store = ActivityCenterStore()
        #expect(store.state == .unavailable)
        #expect(store.items.isEmpty)
        #expect(store.attentionCount == 0)
        #expect(store.filtered(by: nil).isEmpty)
    }

    @Test func badgeCountsActiveReadItemsByIndependentCategoriesAndCapsInViewOnly() {
        let suite = "DboardTests.Activity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ActivityCenterPreferencesStore(defaults: defaults)
        var activePreferences = preferences.preferences; activePreferences.badgeMode = .active; preferences.preferences = activePreferences
        let store = ActivityCenterStore(state: .ready, items: [
            item("read-alert", .alert, date: 10, read: .read),
            item("update", .update, date: 20),
            item("future", .agenda, date: 200),
            item("past", .agenda, date: 50),
            item("resolved", .alert, date: 30, resolution: .resolved)
        ], defaults: defaults, preferencesStore: preferences)
        #expect(store.badgeCount(now: Date(timeIntervalSince1970: 100)) == 2)
        var changed = preferences.preferences
        changed.badgeIncludesAlerts = false; changed.badgeIncludesUpdates = false; changed.badgeIncludesAgenda = true
        preferences.preferences = changed
        #expect(store.badgeCount(now: Date(timeIntervalSince1970: 100)) == 1)
    }

    @Test func readAndHiddenStatesPersistForSameRevisionAndResetForNewRevision() {
        let suite = "DboardTests.Activity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = item("persistent", .update, date: 10, title: "Version 1")
        var first: ActivityCenterStore? = ActivityCenterStore(state: .ready, items: [original], defaults: defaults)
        first?.markRead(id: original.id)
        first?.hide(id: original.id)
        #expect(first?.filtered(by: nil).isEmpty == true)
        first = nil

        let relaunched = ActivityCenterStore(state: .ready, items: [original], defaults: defaults)
        #expect(relaunched.item(id: original.id)?.readState == .read)
        #expect(relaunched.filtered(by: nil).isEmpty)
        relaunched.revealAllHidden()
        #expect(relaunched.filtered(by: nil).count == 1)

        let revised = item("persistent", .update, date: 99, title: "Version 2")
        relaunched.receive([revised])
        #expect(relaunched.item(id: revised.id)?.readState == .unread)
        #expect(relaunched.filtered(by: nil).count == 1)
    }

    @Test func identicalUpdateRevisionIgnoresVolatileDateAndProgress() {
        let base = ActivityItem(
            id: .init(rawValue: "update"), category: .update, source: .homeAssistant,
            title: "Core", summary: "1 → 2", date: Date(timeIntervalSince1970: 1),
            presentation: .init(symbol: "bell", tint: .blue),
            additionalInformation: ["Entité": "update.core", "Progression": "1 %"]
        )
        var changed = base
        changed = ActivityItem(
            id: base.id, category: base.category, source: base.source, title: base.title,
            summary: base.summary, date: Date(timeIntervalSince1970: 99),
            presentation: base.presentation,
            additionalInformation: ["Entité": "update.core", "Progression": "80 %"]
        )
        #expect(base.revisionFingerprint == changed.revisionFingerprint)
    }

    @Test func badgeReturnsRealCountBeyondNinetyNineAndHiddenItemsDoNotContribute() {
        let suite = "DboardTests.Activity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let values = (0..<101).map { item("alert-\($0)", .alert, date: TimeInterval($0)) }
        let store = ActivityCenterStore(state: .ready, items: values, defaults: defaults)
        #expect(store.badgeCount(now: .now) == 101)
        store.hide(id: values[0].id)
        #expect(store.badgeCount(now: .now) == 100)
        #expect(store.count(for: .alert) == 100)
    }

    @Test func badgeModeUnreadDropsImmediatelyAfterConsultationWhileActiveModeDoesNot() {
        let suite = "DboardTests.Activity.\(UUID().uuidString)"; let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ActivityCenterStore(state: .ready, items: [item("alert", .alert, date: 1)], defaults: defaults)
        #expect(store.badgeCount(now: .now) == 1)
        store.markRead(id: .init(rawValue: "alert"))
        #expect(store.badgeCount(now: .now) == 0)
        var preferences = store.preferencesStore.preferences; preferences.badgeMode = .active; store.preferencesStore.preferences = preferences
        #expect(store.badgeCount(now: .now) == 1)
    }


    private func item(
        _ id: String,
        _ category: ActivityCategory,
        date: TimeInterval,
        title: String = "Titre",
        priority: ActivityPriority = .normal,
        read: ActivityReadState = .unread,
        resolution: ActivityResolutionState = .active
    ) -> ActivityItem {
        ActivityItem(
            id: .init(rawValue: id), category: category, source: .system,
            title: title, summary: "Résumé", date: Date(timeIntervalSince1970: date),
            priority: priority, resolutionState: resolution, readState: read,
            presentation: .init(symbol: "bell", tint: .blue)
        )
    }
}
