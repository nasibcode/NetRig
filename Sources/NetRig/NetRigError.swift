import Foundation

public enum NetRigError: Error, Sendable, Equatable, LocalizedError {
    case invalidURL(String)
    case encoding(String)
    case transport(String)
    case http(status: Int, body: Data)
    case decoding(String)
    case cancelled
    case pinning(String)
    case retryExhausted(underlying: String)
    case unmatchedMock(EndpointID)
    case fixture(String)
    case refreshReturnedNil
    case refreshFailed(String)
    case stillUnauthorized(body: Data)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let value): "Invalid URL: \(value)"
        case .encoding(let value): "Encoding failed: \(value)"
        case .transport(let value): "Transport failed: \(value)"
        case .http(let status, _): "HTTP \(status)"
        case .decoding(let value): "Decoding failed: \(value)"
        case .cancelled: "Request cancelled"
        case .pinning(let value): "Pinning failed: \(value)"
        case .retryExhausted(let underlying): "Retry exhausted: \(underlying)"
        case .unmatchedMock(let id): "No mock fixture for \(id)"
        case .fixture(let value): "Fixture error: \(value)"
        case .refreshReturnedNil: "Token refresh returned nil"
        case .refreshFailed(let value): "Token refresh failed: \(value)"
        case .stillUnauthorized: "Still unauthorized after token refresh"
        }
    }

    public var isCancellation: Bool {
        if case .cancelled = self { return true }
        return false
    }

    /// Failures that must not be retried as if they were a flaky transport error.
    public var blocksAutomaticRetry: Bool {
        switch self {
        case .cancelled, .refreshReturnedNil, .refreshFailed, .stillUnauthorized, .pinning:
            true
        default:
            false
        }
    }

    public static func from(_ error: Error) -> NetRigError {
        if let error = error as? NetRigError { return error }
        if error is CancellationError { return .cancelled }
        let urlError = error as NSError
        if urlError.domain == NSURLErrorDomain, urlError.code == NSURLErrorCancelled {
            return .cancelled
        }
        return .transport(String(describing: error))
    }
}

public struct NetworkResponse: Sendable {
    public var data: Data
    public var urlResponse: URLResponse
    public var wasMocked: Bool

    public init(data: Data, urlResponse: URLResponse, wasMocked: Bool = false) {
        self.data = data
        self.urlResponse = urlResponse
        self.wasMocked = wasMocked
    }

    public var http: HTTPURLResponse? {
        urlResponse as? HTTPURLResponse
    }

    public var statusCode: Int? {
        http?.statusCode
    }
}

public struct PreparedRequest: Sendable {
    public var urlRequest: URLRequest
    public var endpointID: EndpointID
    public var method: HTTPMethod
    public var path: String
    public var attempt: Int
    public var retryPolicy: RetryPolicy?
    public var excludeInterceptorIDs: Set<InterceptorID>
    public var interceptorWhitelist: InterceptorScope

    public init(
        urlRequest: URLRequest,
        endpointID: EndpointID,
        method: HTTPMethod,
        path: String,
        attempt: Int = 1,
        retryPolicy: RetryPolicy? = nil,
        excludeInterceptorIDs: Set<InterceptorID> = [],
        interceptorWhitelist: InterceptorScope = .all
    ) {
        self.urlRequest = urlRequest
        self.endpointID = endpointID
        self.method = method
        self.path = path
        self.attempt = attempt
        self.retryPolicy = retryPolicy
        self.excludeInterceptorIDs = excludeInterceptorIDs
        self.interceptorWhitelist = interceptorWhitelist
    }

    public var host: String? {
        urlRequest.url?.host
    }

    public func allows(_ interceptorID: InterceptorID) -> Bool {
        if excludeInterceptorIDs.contains(interceptorID) { return false }
        switch interceptorWhitelist {
        case .all: return true
        case .none: return false
        case .ids(let ids): return ids.contains(interceptorID)
        }
    }
}
