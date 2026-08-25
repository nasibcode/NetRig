import Foundation
import NetRig

public struct ShapeFingerprint: Sendable, Hashable, Codable {
    public var keys: [String]
    public var kinds: [String: String]

    public init(object: [String: Any]) {
        keys = object.keys.sorted()
        kinds = Dictionary(uniqueKeysWithValues: object.keys.sorted().map { key in
            (key, FixtureIndex.kind(of: object[key] as Any))
        })
    }
}

public struct IndexedFixture: Sendable, Codable, Equatable {
    public var endpointID: String
    public var method: String?
    public var path: String?
    public var envelopeKeys: [String]
    public var fingerprint: [String]
}

public struct FixtureIndex: Sendable, Equatable {
    public var fixtures: [IndexedFixture]
    public var sharedFragments: [String]
    public var commonEnvelopeKeys: [String]

    public init(fixtures: [IndexedFixture], sharedFragments: [String], commonEnvelopeKeys: [String]) {
        self.fixtures = fixtures
        self.sharedFragments = sharedFragments
        self.commonEnvelopeKeys = commonEnvelopeKeys
    }

    public static func build(directory: URL) throws -> FixtureIndex {
        let store = try FixtureStore(directory: directory)
        let sharedDir = directory.appending(path: "_shared")
        let shared = (try? FileManager.default.contentsOfDirectory(at: sharedDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .map { "_shared/\($0.lastPathComponent)" }) ?? []

        let indexed: [IndexedFixture] = store.documents.map { document in
            let object = document.body.value as? [String: Any] ?? [:]
            return IndexedFixture(
                endpointID: document.endpointID.rawValue,
                method: document.match.method?.rawValue,
                path: document.match.path,
                envelopeKeys: object.keys.sorted(),
                fingerprint: ShapeFingerprint(object: object).keys
            )
        }.sorted { $0.endpointID < $1.endpointID }

        let envelopeURL = sharedDir.appending(path: "envelope.json")
        let common: [String]
        if let data = try? Data(contentsOf: envelopeURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            common = object.keys.sorted()
        } else {
            let envelopeCounts = Dictionary(grouping: indexed, by: { $0.envelopeKeys })
            common = envelopeCounts.max(by: { $0.value.count < $1.value.count })?.key ?? []
        }
        return FixtureIndex(
            fixtures: indexed,
            sharedFragments: shared.sorted(),
            commonEnvelopeKeys: common
        )
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public func bestReuse(for sample: [String: Any]) -> (envelope: [String], fragment: String?) {
        let sampleKeys = Set(sample.keys)
        let envelope = Set(commonEnvelopeKeys)
        let matchedEnvelope = envelope.isSubset(of: sampleKeys) ? commonEnvelopeKeys : Array(sampleKeys)
        let fragment = sharedFragments.first { name in
            name.contains("user") && sampleKeys.contains("id") && (sampleKeys.contains("name") || sampleKeys.contains("email"))
        }
        return (matchedEnvelope, fragment)
    }

    static func kind(of value: Any) -> String {
        switch value {
        case is String: "string"
        case is NSNumber: "number"
        case is Bool: "bool"
        case is [Any]: "array"
        case is [String: Any]: "object"
        case is NSNull: "null"
        default: "unknown"
        }
    }
}

extension FixtureIndex: Codable {}
