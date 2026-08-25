import Foundation
import NetRig

public enum UnmatchedMockBehavior: Sendable, Equatable {
    case fail
    case passthrough
}

public enum MockScope: Sendable, Equatable {
    case all
    case endpointIDs(Set<EndpointID>)

    public func includes(_ id: EndpointID) -> Bool {
        switch self {
        case .all: true
        case .endpointIDs(let ids): ids.contains(id)
        }
    }
}

public struct FixtureMatch: Sendable, Equatable, Codable {
    public var method: HTTPMethod?
    public var path: String?

    public init(method: HTTPMethod? = nil, path: String? = nil) {
        self.method = method
        self.path = path
    }
}

public struct FixtureDocument: Sendable, Equatable {
    public var endpointID: EndpointID
    public var match: FixtureMatch
    public var status: Int
    public var headers: [String: String]
    public var delay: Duration
    public var body: AnySendableJSON

    public init(
        endpointID: EndpointID,
        match: FixtureMatch = FixtureMatch(),
        status: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"],
        delay: Duration = .zero,
        body: AnySendableJSON
    ) {
        self.endpointID = endpointID
        self.match = match
        self.status = status
        self.headers = headers
        self.delay = delay
        self.body = body
    }
}

public struct AnySendableJSON: Sendable, Equatable {
    public var data: Data

    public init(_ value: Any) {
        if value is NSNull {
            self.data = Data("null".utf8)
        } else if JSONSerialization.isValidJSONObject(value),
                  let encoded = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
            self.data = encoded
        } else if let string = value as? String {
            self.data = Data(string.utf8)
        } else if let encoded = try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys]) {
            self.data = encoded
        } else {
            self.data = Data()
        }
    }

    public init(data: Data) {
        self.data = data
    }

    public var value: Any {
        (try? JSONSerialization.jsonObject(with: data)) ?? NSNull()
    }

    public static func == (lhs: AnySendableJSON, rhs: AnySendableJSON) -> Bool {
        lhs.data == rhs.data
    }
}

public struct FixtureStore: Sendable {
    public var documents: [FixtureDocument]
    private let root: URL?

    public init(documents: [FixtureDocument], root: URL? = nil) {
        self.documents = documents
        self.root = root
    }

    public init(directory: URL) throws {
        root = directory
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
        var loaded: [FixtureDocument] = []
        for file in files {
            if file.lastPathComponent.hasPrefix("_") { continue }
            loaded.append(try Self.loadDocument(at: file, root: directory))
        }
        let nested = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
        for item in nested {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir)
            if isDir.boolValue, item.lastPathComponent != "_shared" {
                let nestedFiles = try FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "json" }
                for file in nestedFiles {
                    loaded.append(try Self.loadDocument(at: file, root: directory))
                }
            }
        }
        documents = loaded
    }

    public init(bundle: Bundle, subdirectory: String = "Fixtures") throws {
        guard let url = bundle.url(forResource: subdirectory, withExtension: nil)
                ?? bundle.resourceURL?.appending(path: subdirectory) else {
            throw NetRigError.fixture("Missing \(subdirectory) in bundle")
        }
        try self.init(directory: url)
    }

    public func document(for request: PreparedRequest) -> FixtureDocument? {
        if let exact = documents.first(where: { $0.endpointID == request.endpointID }) {
            return exact
        }
        return documents.first { doc in
            let methodOK = doc.match.method == nil || doc.match.method == request.method
            let pathOK = doc.match.path == nil || doc.match.path == request.path
            return methodOK && pathOK && doc.match.method != nil
        }
    }

    public static func loadDocument(at file: URL, root: URL) throws -> FixtureDocument {
        let data = try Data(contentsOf: file)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NetRigError.fixture("Fixture is not an object: \(file.lastPathComponent)")
        }
        guard let id = json["endpointID"] as? String else {
            throw NetRigError.fixture("Missing endpointID in \(file.lastPathComponent)")
        }
        var match = FixtureMatch()
        if let matchJSON = json["match"] as? [String: Any] {
            if let method = matchJSON["method"] as? String {
                match.method = HTTPMethod(rawValue: method)
            }
            match.path = matchJSON["path"] as? String
        }
        let status = json["status"] as? Int ?? 200
        let headers = json["headers"] as? [String: String] ?? ["Content-Type": "application/json"]
        let delayMs = json["delay"] as? Double ?? 0
        let resolvedBody: Any
        if let bodyFile = json["bodyFile"] as? String {
            let bodyURL = root.appending(path: bodyFile)
            let bodyData = try Data(contentsOf: bodyURL)
            resolvedBody = try JSONSerialization.jsonObject(with: bodyData)
        } else if json["body"] is NSNull || json["body"] == nil {
            resolvedBody = NSNull()
        } else if let body = json["body"] {
            resolvedBody = try FragmentResolver.resolve(body, root: root)
        } else {
            resolvedBody = NSNull()
        }
        return FixtureDocument(
            endpointID: EndpointID(id),
            match: match,
            status: status,
            headers: headers,
            delay: .milliseconds(delayMs),
            body: AnySendableJSON(resolvedBody)
        )
    }
}

enum FragmentResolver {
    static func resolve(_ value: Any, root: URL) throws -> Any {
        if let array = value as? [Any] {
            return try array.map { try resolve($0, root: root) }
        }
        guard var dict = value as? [String: Any] else { return value }

        if let envelope = dict.removeValue(forKey: "$envelope") as? String {
            var template = try loadFragment(envelope, root: root)
            let rest = try resolve(dict, root: root)
            if let restDict = rest as? [String: Any] {
                template.merge(restDict) { _, new in new }
            } else {
                template["data"] = rest
            }
            return template
        }

        if let ref = dict.removeValue(forKey: "$ref") as? String {
            var referenced = try loadFragment(ref, root: root)
            let overlay = try resolve(dict, root: root)
            if let overlayDict = overlay as? [String: Any] {
                referenced.merge(overlayDict) { _, new in new }
            }
            return referenced
        }

        return try dict.mapValues { try resolve($0, root: root) }
    }

    static func loadFragment(_ relative: String, root: URL) throws -> [String: Any] {
        let url = root.appending(path: relative)
        let data = try Data(contentsOf: url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NetRigError.fixture("Fragment \(relative) is not an object")
        }
        return json
    }
}

public struct MockTransport: Transport {
    public var store: FixtureStore
    public var unmatched: UnmatchedMockBehavior
    public var scope: MockScope
    public var passthrough: (any Transport)?

    public init(
        store: FixtureStore,
        unmatched: UnmatchedMockBehavior = .fail,
        scope: MockScope = .all,
        passthrough: (any Transport)? = nil
    ) {
        self.store = store
        self.unmatched = unmatched
        self.scope = scope
        self.passthrough = passthrough
    }

    public func perform(_ request: PreparedRequest) async throws -> NetworkResponse {
        if scope.includes(request.endpointID), let fixture = store.document(for: request) {
            if fixture.delay != .zero {
                try await Task.sleep(for: fixture.delay)
            }
            try Task.checkCancellation()
            let data = fixture.body.data == Data("null".utf8) ? Data() : fixture.body.data
            let url = request.urlRequest.url ?? URL(string: "https://mock.local")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: fixture.status,
                httpVersion: "HTTP/1.1",
                headerFields: fixture.headers
            )!
            return NetworkResponse(data: data, urlResponse: response, wasMocked: true)
        }

        switch unmatched {
        case .fail:
            throw NetRigError.unmatchedMock(request.endpointID)
        case .passthrough:
            guard let passthrough else {
                throw NetRigError.unmatchedMock(request.endpointID)
            }
            return try await passthrough.perform(request)
        }
    }
}

public extension NetRigConfiguration {
    static func mocked(
        baseURL: URL,
        store: FixtureStore,
        unmatched: UnmatchedMockBehavior = .fail,
        observers: [any NetworkObserver] = [],
        encoder: RequestEncoder = RequestEncoder()
    ) -> NetRigConfiguration {
        NetRigConfiguration(
            baseURL: baseURL,
            transport: MockTransport(store: store, unmatched: unmatched),
            observers: observers,
            encoder: encoder
        )
    }
}
