import Foundation
import NetRig

public enum SampleKind: String, Sendable, Equatable {
    case openapi
    case postman
    case rawJSON
    case netrigFixture
    case unknown
}

public struct ExtractedExample: Sendable, Equatable {
    public var kind: SampleKind
    public var path: String?
    public var method: String?
    public var status: Int
    public var body: AnySendableJSON
    public var sourceDescription: String

    public init(kind: SampleKind, path: String?, method: String?, status: Int, body: AnySendableJSON, sourceDescription: String) {
        self.kind = kind
        self.path = path
        self.method = method
        self.status = status
        self.body = body
        self.sourceDescription = sourceDescription
    }
}

public enum SampleSource: Sendable {
    public static func classify(_ data: Data, filename: String? = nil) -> SampleKind {
        let name = filename?.lowercased() ?? ""
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if object["openapi"] != nil || object["swagger"] != nil { return .openapi }
            if object["info"] != nil, object["item"] != nil { return .postman }
            if object["endpointID"] != nil, object["body"] != nil || object["match"] != nil { return .netrigFixture }
            return .rawJSON
        }
        let text = String(decoding: data, as: UTF8.self)
        if name.hasSuffix(".yaml") || name.hasSuffix(".yml") || text.contains("openapi:") || text.contains("swagger:") {
            return .openapi
        }
        return .unknown
    }

    public static func classify(text: String, filename: String? = nil) -> SampleKind {
        classify(Data(text.utf8), filename: filename)
    }

    public static func extract(
        data: Data,
        filename: String? = nil,
        preferredPath: String? = nil,
        preferredMethod: String? = nil
    ) throws -> ExtractedExample {
        let kind = classify(data, filename: filename)
        switch kind {
        case .openapi:
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return try extractOpenAPIJSON(object, preferredPath: preferredPath, preferredMethod: preferredMethod)
            }
            return try extractOpenAPIYAML(String(decoding: data, as: UTF8.self), preferredPath: preferredPath, preferredMethod: preferredMethod)
        case .postman:
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NetRigError.fixture("Postman collection is not JSON")
            }
            return try extractPostman(object, preferredPath: preferredPath, preferredMethod: preferredMethod)
        case .netrigFixture:
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NetRigError.fixture("Fixture is not JSON")
            }
            let body = object["body"] ?? NSNull()
            return ExtractedExample(
                kind: .netrigFixture,
                path: (object["match"] as? [String: Any])?["path"] as? String,
                method: (object["match"] as? [String: Any])?["method"] as? String,
                status: object["status"] as? Int ?? 200,
                body: AnySendableJSON(body),
                sourceDescription: "NetRig fixture \(filename ?? "attachment")"
            )
        case .rawJSON:
            let object = try JSONSerialization.jsonObject(with: data)
            return ExtractedExample(
                kind: .rawJSON,
                path: preferredPath,
                method: preferredMethod,
                status: 200,
                body: AnySendableJSON(object),
                sourceDescription: "Raw JSON \(filename ?? "attachment")"
            )
        case .unknown:
            if let json = extractJSONObject(from: String(decoding: data, as: UTF8.self)) {
                return ExtractedExample(
                    kind: .rawJSON,
                    path: preferredPath,
                    method: preferredMethod,
                    status: 200,
                    body: AnySendableJSON(json),
                    sourceDescription: "JSON found in text"
                )
            }
            throw NetRigError.fixture("Could not classify sample. Attach OpenAPI, Postman, or JSON.")
        }
    }

    public static func extractJSONObject(from text: String) -> Any? {
        if let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            return object
        }
        guard let start = text.firstIndex(of: "{") ?? text.firstIndex(of: "["),
              let end = text.lastIndex(of: "}") ?? text.lastIndex(of: "]") else {
            return nil
        }
        let slice = String(text[start...end])
        return try? JSONSerialization.jsonObject(with: Data(slice.utf8))
    }

    public static func composeFixture(
        endpointID: EndpointID,
        example: ExtractedExample,
        index: FixtureIndex
    ) -> [String: Any] {
        var body: Any = example.body.value
        if let object = body as? [String: Any] {
            let reuse = index.bestReuse(for: object)
            var composed: [String: Any] = object
            if !reuse.envelope.isEmpty, Set(reuse.envelope).isSubset(of: Set(object.keys)), let fragment = reuse.fragment {
                var data: [String: Any] = ["$ref": fragment]
                if let nested = object["data"] as? [String: Any] {
                    data.merge(nested) { _, new in new }
                    data["$ref"] = fragment
                }
                composed = ["$envelope": "_shared/envelope.json", "data": data]
            } else if index.sharedFragments.contains("_shared/envelope.json"), object["data"] != nil {
                composed = ["$envelope": "_shared/envelope.json"]
                composed.merge(object) { _, new in new }
            }
            body = composed
        }
        var document: [String: Any] = [
            "endpointID": endpointID.rawValue,
            "status": example.status,
            "headers": ["Content-Type": "application/json"],
            "body": body,
        ]
        if example.method != nil || example.path != nil {
            var match: [String: String] = [:]
            if let method = example.method { match["method"] = method }
            if let path = example.path { match["path"] = path }
            document["match"] = match
        }
        return document
    }

    private static func extractOpenAPIJSON(
        _ object: [String: Any],
        preferredPath: String?,
        preferredMethod: String?
    ) throws -> ExtractedExample {
        let examples = collectOpenAPIExamples(object)
        let chosen = try choose(examples, preferredPath: preferredPath, preferredMethod: preferredMethod)
        return ExtractedExample(
            kind: .openapi,
            path: chosen.path,
            method: chosen.method,
            status: chosen.status,
            body: AnySendableJSON(chosen.body),
            sourceDescription: "OpenAPI example \(chosen.method) \(chosen.path) \(chosen.status)"
        )
    }

    private static func extractOpenAPIYAML(
        _ text: String,
        preferredPath: String?,
        preferredMethod: String?
    ) throws -> ExtractedExample {
        if let json = extractJSONObject(from: text) {
            return ExtractedExample(
                kind: .openapi,
                path: preferredPath,
                method: preferredMethod,
                status: 200,
                body: AnySendableJSON(json),
                sourceDescription: "JSON example embedded in OpenAPI YAML"
            )
        }
        throw NetRigError.fixture("OpenAPI YAML needs a JSON example block, or provide JSON OpenAPI.")
    }

    private struct Candidate: Equatable {
        var path: String
        var method: String
        var status: Int
        var body: Any

        static func == (lhs: Candidate, rhs: Candidate) -> Bool {
            lhs.path == rhs.path && lhs.method == rhs.method && lhs.status == rhs.status
        }
    }

    private static func collectOpenAPIExamples(_ object: [String: Any]) -> [Candidate] {
        guard let paths = object["paths"] as? [String: Any] else { return [] }
        var results: [Candidate] = []
        for (path, pathValue) in paths {
            guard let methods = pathValue as? [String: Any] else { continue }
            for (method, opValue) in methods {
                guard let op = opValue as? [String: Any],
                      let responses = op["responses"] as? [String: Any] else { continue }
                for (statusKey, responseValue) in responses {
                    let status = Int(statusKey) ?? (statusKey == "default" ? 200 : 0)
                    guard (200...201).contains(status) || statusKey.hasPrefix("2") else { continue }
                    guard let response = responseValue as? [String: Any] else { continue }
                    if let example = firstExample(in: response) {
                        results.append(Candidate(path: path, method: method.uppercased(), status: status == 0 ? 200 : status, body: example))
                    }
                }
            }
        }
        return results
    }

    private static func firstExample(in response: [String: Any]) -> Any? {
        if let content = response["content"] as? [String: Any] {
            for (_, media) in content {
                guard let media = media as? [String: Any] else { continue }
                if let example = media["example"] { return example }
                if let examples = media["examples"] as? [String: Any] {
                    for (_, item) in examples {
                        if let item = item as? [String: Any], let value = item["value"] { return value }
                    }
                }
                if let schema = media["schema"] as? [String: Any], let example = schema["example"] { return example }
            }
        }
        return response["example"]
    }

    private static func extractPostman(_ object: [String: Any], preferredPath: String?, preferredMethod: String?) throws -> ExtractedExample {
        var candidates: [Candidate] = []
        collectPostman(object["item"], pathHint: nil, into: &candidates)
        let chosen = try choose(candidates, preferredPath: preferredPath, preferredMethod: preferredMethod)
        return ExtractedExample(
            kind: .postman,
            path: chosen.path,
            method: chosen.method,
            status: chosen.status,
            body: AnySendableJSON(chosen.body),
            sourceDescription: "Postman example \(chosen.method) \(chosen.path)"
        )
    }

    private static func collectPostman(_ item: Any?, pathHint: String?, into results: inout [Candidate]) {
        guard let array = item as? [Any] else { return }
        for element in array {
            guard let object = element as? [String: Any] else { continue }
            if object["item"] != nil {
                collectPostman(object["item"], pathHint: pathHint, into: &results)
                continue
            }
            let request = object["request"] as? [String: Any]
            let method = (request?["method"] as? String)?.uppercased() ?? "GET"
            let url = request?["url"]
            var path = pathHint ?? ""
            if let urlString = url as? String, let urlObj = URL(string: urlString) {
                path = urlObj.path
            } else if let urlObj = url as? [String: Any] {
                if let pathParts = urlObj["path"] as? [String] {
                    path = "/" + pathParts.joined(separator: "/")
                }
            }
            if let responses = object["response"] as? [Any] {
                for response in responses {
                    guard let response = response as? [String: Any] else { continue }
                    let status = response["code"] as? Int ?? 200
                    if let body = response["body"] as? String,
                       let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) {
                        results.append(Candidate(path: path, method: method, status: status, body: json))
                    }
                }
            }
        }
    }

    private static func choose(_ candidates: [Candidate], preferredPath: String?, preferredMethod: String?) throws -> Candidate {
        if candidates.isEmpty {
            throw NetRigError.fixture("No 200/201 JSON example found in the contract")
        }
        var filtered = candidates
        if let preferredPath {
            let pathFiltered = filtered.filter { $0.path == preferredPath || $0.path.hasSuffix(preferredPath) }
            if !pathFiltered.isEmpty { filtered = pathFiltered }
        }
        if let preferredMethod {
            let methodFiltered = filtered.filter { $0.method == preferredMethod.uppercased() }
            if !methodFiltered.isEmpty { filtered = methodFiltered }
        }
        if filtered.count > 1, preferredPath == nil || preferredMethod == nil {
            let list = filtered.map { "\($0.method) \($0.path) \($0.status)" }.joined(separator: ", ")
            throw NetRigError.fixture("Several examples found (\(list)). Name the path and method.")
        }
        return filtered[0]
    }
}

public enum MockComposer {
    public static func writeFixture(_ document: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
