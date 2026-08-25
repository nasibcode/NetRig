import Foundation

public struct EndpointID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public var description: String { rawValue }
}

public struct InterceptorID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public var description: String { rawValue }

    public static let headers: InterceptorID = "headers"
    public static let auth: InterceptorID = "auth"
    public static let retry: InterceptorID = "retry"
    public static let observer: InterceptorID = "observer"
}

public enum HTTPMethod: String, Sendable, Codable, Hashable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
    case head = "HEAD"
    case options = "OPTIONS"

    public var isIdempotent: Bool {
        switch self {
        case .get, .put, .delete, .head, .options: true
        case .post, .patch: false
        }
    }
}

public struct HTTPHeaders: Sendable, Equatable, ExpressibleByDictionaryLiteral {
    public var fields: [String: String]

    public init(_ fields: [String: String] = [:]) {
        var normalized: [String: String] = [:]
        for (key, value) in fields {
            normalized[Self.canonical(key)] = value
        }
        self.fields = normalized
    }

    public init(dictionaryLiteral elements: (String, String)...) {
        var fields: [String: String] = [:]
        for (key, value) in elements {
            fields[Self.canonical(key)] = value
        }
        self.fields = fields
    }

    public subscript(name: String) -> String? {
        get { fields[Self.canonical(name)] }
        set { fields[Self.canonical(name)] = newValue }
    }

    public mutating func merge(_ other: HTTPHeaders, uniquingKeysWith: (String, String) -> String = { _, new in new }) {
        fields.merge(other.fields, uniquingKeysWith: uniquingKeysWith)
    }

    public func applying(to request: inout URLRequest) {
        for (key, value) in fields {
            request.setValue(value, forHTTPHeaderField: key)
        }
    }

    public static func canonical(_ name: String) -> String {
        name.lowercased()
    }
}

public enum BodyEncoding: Sendable, Hashable {
    case json
    case urlForm
    case multipart(boundary: String)
    case empty
    case raw
}

public struct EmptyBody: Sendable, Codable, Equatable {
    public init() {}
}

public enum InterceptorScope: Sendable, Equatable {
    case all
    case none
    case ids(Set<InterceptorID>)
}

public struct EndpointMatcher: Sendable, Equatable {
    public var endpointIDs: Set<EndpointID>?
    public var pathPrefixes: [String]
    public var hosts: Set<String>
    public var methods: Set<HTTPMethod>?

    public static let all = EndpointMatcher()

    public init(
        endpointIDs: Set<EndpointID>? = nil,
        pathPrefixes: [String] = [],
        hosts: Set<String> = [],
        methods: Set<HTTPMethod>? = nil
    ) {
        self.endpointIDs = endpointIDs
        self.pathPrefixes = pathPrefixes
        self.hosts = hosts
        self.methods = methods
    }

    public func matches(id: EndpointID, method: HTTPMethod, path: String, host: String?) -> Bool {
        if let endpointIDs, !endpointIDs.contains(id) { return false }
        if let methods, !methods.contains(method) { return false }
        if !pathPrefixes.isEmpty, !pathPrefixes.contains(where: { path.hasPrefix($0) }) { return false }
        if !hosts.isEmpty {
            guard let host, hosts.contains(host) else { return false }
        }
        return true
    }
}

public struct RetryPolicy: Sendable, Equatable {
    public var maxAttempts: Int
    public var baseDelay: Duration
    public var jitter: Double
    public var retryableStatusCodes: Set<Int>
    public var retryNonIdempotent: Bool

    public static let `default` = RetryPolicy()

    public init(
        maxAttempts: Int = 3,
        baseDelay: Duration = .milliseconds(200),
        jitter: Double = 0.2,
        retryableStatusCodes: Set<Int> = [408, 429, 500, 502, 503, 504],
        retryNonIdempotent: Bool = false
    ) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.jitter = jitter
        self.retryableStatusCodes = retryableStatusCodes
        self.retryNonIdempotent = retryNonIdempotent
    }
}

public enum RetryDecision: Sendable, Equatable {
    case retry(after: Duration)
    case doNotRetry
    case cancel
}

public protocol Endpoint: Sendable {
    associatedtype RequestBody: Sendable
    associatedtype Response: Decodable & Sendable

    var id: EndpointID { get }
    var method: HTTPMethod { get }
    var path: String { get }
    var query: [URLQueryItem] { get }
    var headers: HTTPHeaders { get }
    var body: RequestBody { get }
    var encoding: BodyEncoding { get }
    var timeout: TimeInterval? { get }
    var cachePolicy: URLRequest.CachePolicy? { get }
    var retryPolicy: RetryPolicy? { get }
    var interceptorWhitelist: InterceptorScope { get }
    var excludeInterceptorIDs: Set<InterceptorID> { get }
}

public extension Endpoint {
    var query: [URLQueryItem] { [] }
    var headers: HTTPHeaders { HTTPHeaders() }
    var encoding: BodyEncoding { method == .get || method == .head ? .empty : .json }
    var timeout: TimeInterval? { nil }
    var cachePolicy: URLRequest.CachePolicy? { nil }
    var retryPolicy: RetryPolicy? { nil }
    var interceptorWhitelist: InterceptorScope { .all }
    var excludeInterceptorIDs: Set<InterceptorID> { [] }
}

public extension Endpoint where RequestBody == EmptyBody {
    var body: EmptyBody { EmptyBody() }
    var encoding: BodyEncoding { .empty }
}
