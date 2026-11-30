import Foundation

nonisolated enum HAEntityDecoder {
    static func compactDelta(from value: JSONValue) throws -> HAEntityDelta {
        guard let event = value.objectValue else { throw HAEntityDecodingError.invalidPayload }
        var delta = HAEntityDelta()
        let dates = HAEntityDateParser()
        if let added = event["a"]?.objectValue {
            for (index, pair) in added.enumerated() {
                if index.isMultiple(of: 256) { try Task.checkCancellation() }
                delta.added[pair.key] = try compressedEntity(id: pair.key, value: pair.value, dates: dates)
            }
        }
        if let changed = event["c"]?.objectValue {
            for (index, pair) in changed.enumerated() {
                if index.isMultiple(of: 256) { try Task.checkCancellation() }
                delta.changed[pair.key] = try compressedChange(pair.value, dates: dates)
            }
        }
        if let removed = event["r"]?.arrayValue {
            delta.removed = Set(removed.compactMap(\.stringValue))
        }
        return delta
    }

    static func fullStates(from value: JSONValue) throws -> [HAEntity] {
        guard let states = value.arrayValue else { throw HAEntityDecodingError.invalidPayload }
        let dates = HAEntityDateParser()
        return try states.enumerated().map { index, item in
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            return try fullEntity(from: item, dates: dates)
        }
    }

    static func indexedStates(from value: JSONValue) throws -> [String: HAEntity] {
        guard let states = value.arrayValue else { throw HAEntityDecodingError.invalidPayload }
        var result: [String: HAEntity] = [:]
        let dates = HAEntityDateParser()
        result.reserveCapacity(states.count)
        for (index, item) in states.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let entity = try fullEntity(from: item, dates: dates)
            result[entity.entityID] = entity
        }
        return result
    }

    private static func fullEntity(from value: JSONValue, dates: HAEntityDateParser) throws -> HAEntity {
        guard let object = value.objectValue, let id = object["entity_id"]?.stringValue,
              let state = object["state"]?.stringValue else { throw HAEntityDecodingError.invalidPayload }
        return HAEntity(entityID: id, state: state, attributes: object["attributes"]?.objectValue ?? [:],
            lastChanged: dates.date(object["last_changed"]), lastUpdated: dates.date(object["last_updated"]),
            context: context(object["context"]))
    }

    static func stateChangedEntity(from value: JSONValue) throws -> HAEntity? {
        guard let data = value.objectValue?["data"]?.objectValue else { throw HAEntityDecodingError.invalidPayload }
        guard let newState = data["new_state"], newState != .null else { return nil }
        return try fullEntity(from: newState, dates: HAEntityDateParser())
    }

    static func stateChangedDelta(from value: JSONValue) throws -> HAEntityDelta {
        guard let event = value.objectValue,
              let data = event["data"]?.objectValue,
              let entityID = data["entity_id"]?.stringValue else {
            throw HAEntityDecodingError.invalidPayload
        }
        if data["new_state"] == .null || data["new_state"] == nil {
            return HAEntityDelta(removed: [entityID])
        }
        guard let entity = try stateChangedEntity(from: value) else {
            throw HAEntityDecodingError.invalidPayload
        }
        return HAEntityDelta(added: [entityID: entity])
    }

    private static func compressedEntity(id: String, value: JSONValue, dates: HAEntityDateParser) throws -> HAEntity {
        guard let object = value.objectValue, let state = object["s"]?.stringValue else {
            throw HAEntityDecodingError.invalidPayload
        }
        let lastChanged = compactDate(object["lc"], dates: dates)
        return HAEntity(
            entityID: id, state: state, attributes: object["a"]?.objectValue ?? [:],
            lastChanged: lastChanged,
            lastUpdated: object["lu"] == nil ? lastChanged : compactDate(object["lu"], dates: dates),
            context: context(object["c"])
        )
    }

    private static func compressedChange(_ value: JSONValue, dates: HAEntityDateParser) throws -> HAEntityChange {
        guard let object = value.objectValue else { throw HAEntityDecodingError.invalidPayload }
        let additions = object["+"]?.objectValue ?? [:]
        let attributes = additions["a"]?.objectValue ?? [:]
        // HA sends attribute removals alongside additions, not inside their attributes.
        let removedAttributes = Set(object["-"]?.objectValue?["a"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        let lastChanged = compactDate(additions["lc"], dates: dates)
        let contextValue = additions["c"]
        let contextFields: Set<String>?
        if contextValue?.stringValue != nil { contextFields = ["id"] }
        else if let fields = contextValue?.objectValue { contextFields = Set(fields.keys) }
        else { contextFields = nil }
        return HAEntityChange(
            state: additions["s"]?.stringValue,
            attributes: attributes,
            removedAttributes: removedAttributes,
            lastChanged: lastChanged,
            lastUpdated: additions["lu"] == nil ? lastChanged : compactDate(additions["lu"], dates: dates),
            context: context(contextValue), contextFields: contextFields
        )
    }

    private static func compactDate(_ value: JSONValue?, dates: HAEntityDateParser) -> Date? {
        if case let .number(timestamp) = value {
            guard timestamp.isFinite else { return nil }
            // Compact HA timestamps are Unix seconds, including fractional seconds.
            return Date(timeIntervalSince1970: timestamp)
        }
        // Retain compatibility with existing ISO8601 fixtures and full-state representations.
        return dates.date(value)
    }

    private static func context(_ value: JSONValue?) -> HAContext? {
        if let id = value?.stringValue { return HAContext(id: id, parentID: nil, userID: nil) }
        guard let object = value?.objectValue else { return nil }
        return HAContext(
            id: object["id"]?.stringValue,
            parentID: object["parent_id"]?.stringValue,
            userID: object["user_id"]?.stringValue
        )
    }
}

enum HAEntityDecodingError: Error { case invalidPayload }

/// Confined to one synchronous decode. Large ISO snapshots reuse two lazy
/// formatters instead of allocating them for every date; numeric compact deltas
/// never instantiate a formatter. No shared non-Sendable formatter crosses actors.
nonisolated private final class HAEntityDateParser {
    private lazy var fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private lazy var regular = ISO8601DateFormatter()
    func date(_ value: JSONValue?) -> Date? {
        guard let string = value?.stringValue else { return nil }
        return fractional.date(from: string) ?? regular.date(from: string)
    }
}
