import Foundation

public struct Next: Sendable {
    private let handler: @Sendable (PreparedRequest) async throws -> NetworkResponse

    public init(_ handler: @escaping @Sendable (PreparedRequest) async throws -> NetworkResponse) {
        self.handler = handler
    }

    public func callAsFunction(_ request: PreparedRequest) async throws -> NetworkResponse {
        try await handler(request)
    }
}

public protocol Interceptor: Sendable {
    var id: InterceptorID { get }
    var match: EndpointMatcher { get }
    func intercept(_ request: PreparedRequest, next: Next) async throws -> NetworkResponse
}

public extension Interceptor {
    var match: EndpointMatcher { .all }
}

enum InterceptorChain {
    static func build(interceptors: [any Interceptor], transport: any Transport) -> Next {
        var current = Next { request in
            try await transport.perform(request)
        }
        for interceptor in interceptors.reversed() {
            let next = current
            current = Next { request in
                guard request.allows(interceptor.id),
                      interceptor.match.matches(
                        id: request.endpointID,
                        method: request.method,
                        path: request.path,
                        host: request.host
                      )
                else {
                    return try await next(request)
                }
                return try await interceptor.intercept(request, next: next)
            }
        }
        return current
    }
}

public struct HeaderInterceptor: Interceptor {
    public var id: InterceptorID = .headers
    public var match: EndpointMatcher
    public var headers: HTTPHeaders

    public init(headers: HTTPHeaders, match: EndpointMatcher = .all) {
        self.headers = headers
        self.match = match
    }

    public func intercept(_ request: PreparedRequest, next: Next) async throws -> NetworkResponse {
        var prepared = request
        headers.applying(to: &prepared.urlRequest)
        return try await next(prepared)
    }
}

/// `refresh()` must store the new token so later `accessToken()` calls return it.
/// The interceptor only puts the returned string on the immediate retry.
public protocol AuthTokenProviding: Sendable {
    func accessToken() async -> String?
    func refresh() async throws -> String?
}

public actor AuthRefreshGate {
    private var inFlight: Task<String?, Error>?

    public init() {}

    public func refresh(_ provider: any AuthTokenProviding) async throws -> String? {
        let task: Task<String?, Error>
        if let inFlight {
            task = inFlight
        } else {
            task = Task.detached {
                try await provider.refresh()
            }
            inFlight = task
            Task.detached {
                _ = await task.result
                await self.clear(task)
            }
        }
        let value = try await Self.join(task)
        try Task.checkCancellation()
        return value
    }

    /// Wait without tying the caller’s cancellation to the coalesced refresh task.
    nonisolated private static func join(_ task: Task<String?, Error>) async throws -> String? {
        try await withUnsafeThrowingContinuation { continuation in
            Task.detached {
                continuation.resume(with: await task.result)
            }
        }
    }

    private func clear(_ task: Task<String?, Error>) {
        if inFlight == task {
            inFlight = nil
        }
    }
}

public struct AuthInterceptor: Interceptor {
    public var id: InterceptorID = .auth
    public var match: EndpointMatcher
    public var headerName: String
    public var scheme: String
    private let provider: any AuthTokenProviding
    private let gate: AuthRefreshGate

    public init(
        provider: any AuthTokenProviding,
        gate: AuthRefreshGate = AuthRefreshGate(),
        headerName: String = "Authorization",
        scheme: String = "Bearer",
        match: EndpointMatcher = .all
    ) {
        self.provider = provider
        self.gate = gate
        self.headerName = headerName
        self.scheme = scheme
        self.match = match
    }

    public func intercept(_ request: PreparedRequest, next: Next) async throws -> NetworkResponse {
        var prepared = request
        if let token = await provider.accessToken() {
            prepared.urlRequest.setValue("\(scheme) \(token)", forHTTPHeaderField: headerName)
        }
        let response = try await next(prepared)
        guard response.statusCode == 401 else { return response }

        let refreshed: String?
        do {
            refreshed = try await gate.refresh(provider)
        } catch {
            throw Self.mapRefreshError(error)
        }
        guard let refreshed else {
            throw NetRigError.refreshReturnedNil
        }
        var retry = prepared
        retry.attempt += 1
        retry.urlRequest.setValue("\(scheme) \(refreshed)", forHTTPHeaderField: headerName)
        let retried = try await next(retry)
        if retried.statusCode == 401 {
            throw NetRigError.stillUnauthorized(body: retried.data)
        }
        return retried
    }

    private static func mapRefreshError(_ error: Error) -> NetRigError {
        if let error = error as? NetRigError { return error }
        let mapped = NetRigError.from(error)
        if mapped.isCancellation { return .cancelled }
        return .refreshFailed(String(describing: error))
    }
}

public struct RetryInterceptor: Interceptor {
    public var id: InterceptorID = .retry
    public var match: EndpointMatcher
    public var policy: RetryPolicy
    public var sleeper: @Sendable (Duration) async throws -> Void

    public init(
        policy: RetryPolicy = .default,
        match: EndpointMatcher = .all,
        sleeper: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.policy = policy
        self.match = match
        self.sleeper = sleeper
    }

    public func intercept(_ request: PreparedRequest, next: Next) async throws -> NetworkResponse {
        let policy = request.retryPolicy ?? policy
        var current = request
        var lastError: Error = NetRigError.retryExhausted(underlying: "unknown")

        for attempt in 1...policy.maxAttempts {
            try Task.checkCancellation()
            current.attempt = attempt
            do {
                let response = try await next(current)
                if let status = response.statusCode, !(200..<400).contains(status) {
                    switch decide(status: status, error: nil, request: current, policy: policy, attempt: attempt, retryAfter: retryAfter(response)) {
                    case .retry(let delay):
                        try await sleeper(delay)
                        continue
                    case .cancel:
                        throw NetRigError.cancelled
                    case .doNotRetry:
                        return response
                    }
                }
                return response
            } catch {
                lastError = error
                let netRig = NetRigError.from(error)
                if netRig.isCancellation || netRig.blocksAutomaticRetry { throw netRig }
                switch decide(status: nil, error: netRig, request: current, policy: policy, attempt: attempt, retryAfter: nil) {
                case .retry(let delay):
                    try await sleeper(delay)
                    continue
                case .cancel:
                    throw NetRigError.cancelled
                case .doNotRetry:
                    throw netRig
                }
            }
        }
        throw NetRigError.retryExhausted(underlying: String(describing: lastError))
    }

    public func decide(
        status: Int?,
        error: NetRigError?,
        request: PreparedRequest,
        policy: RetryPolicy,
        attempt: Int,
        retryAfter: Duration?
    ) -> RetryDecision {
        if attempt >= policy.maxAttempts { return .doNotRetry }
        if !request.method.isIdempotent && !policy.retryNonIdempotent { return .doNotRetry }
        if let error, error.isCancellation { return .cancel }
        if let error, error.blocksAutomaticRetry { return .doNotRetry }
        let retryable: Bool
        if let status {
            retryable = policy.retryableStatusCodes.contains(status)
        } else {
            retryable = true
        }
        guard retryable else { return .doNotRetry }
        if let retryAfter { return .retry(after: retryAfter) }
        return .retry(after: delay(for: attempt, policy: policy))
    }

    private func delay(for attempt: Int, policy: RetryPolicy) -> Duration {
        let multiplier = pow(2.0, Double(attempt - 1))
        let nanos = Double(policy.baseDelay.components.seconds) * 1_000_000_000
            + Double(policy.baseDelay.components.attoseconds) / 1_000_000_000
        let jitterRange = policy.jitter
        let jitter = Double.random(in: (1 - jitterRange)...(1 + jitterRange))
        let value = nanos * multiplier * jitter
        return .nanoseconds(Int64(value))
    }

    private func retryAfter(_ response: NetworkResponse) -> Duration? {
        guard let value = response.http?.value(forHTTPHeaderField: "Retry-After"),
              let seconds = Double(value) else { return nil }
        return .seconds(seconds)
    }
}

public struct ObserverInterceptor: Interceptor {
    public var id: InterceptorID = .observer
    public var match: EndpointMatcher = .all
    public var observer: any NetworkObserver
    public var redactor: HeaderRedactor
    public var level: NetworkLogLevel

    public init(
        observer: any NetworkObserver,
        redactor: HeaderRedactor = .default,
        level: NetworkLogLevel = .info
    ) {
        self.observer = observer
        self.redactor = redactor
        self.level = level
    }

    public func intercept(_ request: PreparedRequest, next: Next) async throws -> NetworkResponse {
        let started = ContinuousClock.now
        await observer.observe(makeEvent(request: request, phase: .started, duration: .zero, response: nil, error: nil))
        do {
            let response = try await next(request)
            let duration = ContinuousClock.now - started
            let phase: NetworkEventPhase = response.wasMocked ? .mocked : .succeeded
            let reportedPhase: NetworkEventPhase
            if let status = response.statusCode, status >= 400 {
                reportedPhase = .failed
            } else {
                reportedPhase = phase
            }
            await observer.observe(makeEvent(request: request, phase: reportedPhase, duration: duration, response: response, error: nil))
            return response
        } catch {
            let duration = ContinuousClock.now - started
            let netRig = NetRigError.from(error)
            let phase: NetworkEventPhase
            switch netRig {
            case .cancelled: phase = .cancelled
            case .pinning: phase = .pinningFailed
            default: phase = .failed
            }
            await observer.observe(makeEvent(request: request, phase: phase, duration: duration, response: nil, error: netRig))
            throw netRig
        }
    }

    private func makeEvent(
        request: PreparedRequest,
        phase: NetworkEventPhase,
        duration: Duration,
        response: NetworkResponse?,
        error: NetRigError?
    ) -> NetworkEvent {
        let headers = request.urlRequest.allHTTPHeaderFields ?? [:]
        return NetworkEvent(
            endpointID: request.endpointID,
            method: request.method,
            url: request.urlRequest.url,
            phase: phase,
            statusCode: response?.statusCode,
            duration: duration,
            errorCode: error.map { String(describing: $0) },
            attempt: request.attempt,
            attributes: ["mocked": .bool(response?.wasMocked ?? false)],
            redactedHeaders: redactor.redact(headers),
            bodyPreview: response.map { redactor.preview(data: $0.data, level: level) } ?? nil
        )
    }
}
