import Foundation

nonisolated enum HAEntityDecoder {
    static func compactDelta(from value: JSONValue) throws -> HAEntityDelta {
        guard let event = value.objectValue else { throw HAEntityDecodingError.invalidPayload }
        var delta = HAEntityDelta()
        if let added = event["a"]?.objectValue {
            for (entityID, state) in added { delta.added[entityID] = try compressedEntity(id: entityID, value: state) }
        }
        if let changed = event["c"]?.objectValue {
            for (entityID, value) in changed { delta.changed[entityID] = try compressedChange(value) }
        }
        if let removed = event["r"]?.arrayValue {
            delta.removed = Set(removed.compactMap(\.stringValue))
        }
        return delta
    }

    static func fullStates(from value: JSONValue) throws -> [HAEntity] {
        guard let states = value.arrayValue else { throw HAEntityDecodingError.invalidPayload }
        return try states.map { item in
            guard let object = item.objectValue, let id = object["entity_id"]?.stringValue,
                  let state = object["state"]?.stringValue else { throw HAEntityDecodingError.invalidPayload }
            return HAEntity(
                entityID: id, state: state, attributes: object["attributes"]?.objectValue ?? [:],
                lastChanged: HAISO8601.date(object["last_changed"]),
                lastUpdated: HAISO8601.date(object["last_updated"]),
                context: context(object["context"])
            )
        }
    }

    static func stateChangedEntity(from value: JSONValue) throws -> HAEntity? {
        guard let event = value.objectValue,
              let data = event["data"]?.objectValue else { throw HAEntityDecodingError.invalidPayload }
        guard let newState = data["new_state"] else { return nil }
        return try fullStates(from: .array([newState])).first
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

    private static func compressedEntity(id: String, value: JSONValue) throws -> HAEntity {
        guard let object = value.objectValue, let state = object["s"]?.stringValue else {
            throw HAEntityDecodingError.invalidPayload
        }
        return HAEntity(
            entityID: id, state: state, attributes: object["a"]?.objectValue ?? [:],
            lastChanged: HAISO8601.date(object["lc"]), lastUpdated: HAISO8601.date(object["lu"]),
            context: context(object["c"])
        )
    }

    private static func compressedChange(_ value: JSONValue) throws -> HAEntityChange {
        guard let object = value.objectValue else { throw HAEntityDecodingError.invalidPayload }
        let additions = object["+"]?.objectValue ?? [:]
        let removed = object["-"]?.arrayValue?.compactMap(\.stringValue) ?? []
        return HAEntityChange(
            state: additions["s"]?.stringValue,
            attributes: additions["a"]?.objectValue ?? [:],
            removedAttributes: Set(removed),
            lastChanged: HAISO8601.date(additions["lc"]),
            lastUpdated: HAISO8601.date(additions["lu"]),
            context: context(additions["c"])
        )
    }

    private static func context(_ value: JSONValue?) -> HAContext? {
        guard let object = value?.objectValue else { return nil }
        return HAContext(
            id: object["id"]?.stringValue,
            parentID: object["parent_id"]?.stringValue,
            userID: object["user_id"]?.stringValue
        )
    }
}

enum HAEntityDecodingError: Error { case invalidPayload }
