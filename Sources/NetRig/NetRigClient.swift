import Foundation

public struct NetRigConfiguration: Sendable {
    public var baseURL: URL
    public var defaultHeaders: HTTPHeaders
    public var timeout: TimeInterval
    public var interceptors: [any Interceptor]
    public var transport: any Transport
    public var pinning: PinningPolicy
    public var observers: [any NetworkObserver]
    public var encoder: RequestEncoder
    public var logLevel: NetworkLogLevel
    public var redactor: HeaderRedactor

    public init(
        baseURL: URL,
        defaultHeaders: HTTPHeaders = HTTPHeaders(),
        timeout: TimeInterval = 30,
        interceptors: [any Interceptor] = [],
        transport: (any Transport)? = nil,
        pinning: PinningPolicy = .disabled,
        observers: [any NetworkObserver] = [],
        encoder: RequestEncoder = RequestEncoder(),
        logLevel: NetworkLogLevel = .info,
        redactor: HeaderRedactor = .default
    ) {
        self.baseURL = baseURL
        self.defaultHeaders = defaultHeaders
        self.timeout = timeout
        self.pinning = pinning
        self.observers = observers
        self.encoder = encoder
        self.logLevel = logLevel
        self.redactor = redactor

        let resolvedTransport: any Transport
        if let transport {
            resolvedTransport = transport
        } else {
            let evaluator = SPKITrustEvaluator(policy: pinning)
            let delegate = pinning.mode == .disabled ? nil : TrustSessionDelegate(evaluator: evaluator)
            resolvedTransport = URLSessionTransport(trust: delegate)
        }
        self.transport = resolvedTransport

        var pipeline = interceptors
        if pipeline.isEmpty {
            pipeline = []
        }
        self.interceptors = pipeline
    }

    public static func live(
        baseURL: URL,
        defaultHeaders: HTTPHeaders = HTTPHeaders(),
        observers: [any NetworkObserver] = [OSLogObserver()],
        pinning: PinningPolicy = .disabled,
        encoder: RequestEncoder = RequestEncoder()
    ) -> NetRigConfiguration {
        NetRigConfiguration(
            baseURL: baseURL,
            defaultHeaders: defaultHeaders,
            pinning: pinning,
            observers: observers,
            encoder: encoder
        )
    }
}

public actor NetRigClient {
    private var configuration: NetRigConfiguration

    public init(configuration: NetRigConfiguration) {
        self.configuration = configuration
    }

    public func update(_ configuration: NetRigConfiguration) {
        self.configuration = configuration
    }

    public func send<E: Endpoint>(_ endpoint: E) async throws -> E.Response {
        let response = try await sendRaw(endpoint)
        if let status = response.statusCode, !(200..<300).contains(status) {
            throw NetRigError.http(status: status, body: response.data)
        }
        do {
            if E.Response.self == EmptyBody.self {
                return EmptyBody() as! E.Response
            }
            if response.data.isEmpty, let empty = EmptyBody() as? E.Response {
                return empty
            }
            return try configuration.encoder.jsonDecoder.decode(E.Response.self, from: response.data)
        } catch {
            throw NetRigError.decoding(String(describing: error))
        }
    }

    public func sendRaw<E: Endpoint>(_ endpoint: E) async throws -> NetworkResponse {
        try Task.checkCancellation()
        let prepared = try configuration.encoder.encode(
            endpoint,
            baseURL: configuration.baseURL,
            defaultHeaders: configuration.defaultHeaders,
            timeout: configuration.timeout
        )
        let interceptors = assembledInterceptors()
        let chain = InterceptorChain.build(interceptors: interceptors, transport: configuration.transport)
        do {
            return try await chain(prepared)
        } catch {
            throw NetRigError.from(error)
        }
    }

    private func assembledInterceptors() -> [any Interceptor] {
        var interceptors = configuration.interceptors
        if !interceptors.contains(where: { $0.id == .observer }), !configuration.observers.isEmpty {
            interceptors.append(
                ObserverInterceptor(
                    observer: CompositeObserver(configuration.observers),
                    redactor: configuration.redactor,
                    level: configuration.logLevel
                )
            )
        }
        return interceptors
    }
}
