import Foundation
import Observation
import NetRig
import NetRigMock

@MainActor
@Observable
final class AppModel {
    var useMock = true
    var pinningMode: PinningMode = .disabled
    var includeBodies = false
    var lastHeadline = "Nothing sent yet"
    var lastDetail = "Pick a call on Try it, or open a guide. Mock uses bundled JSON; Live hits jsonplaceholder.typicode.com."
    var composedFixtureJSON = ""
    var sourceUsed = ""
    var isRunning = false

    let log: InMemoryEventLog
    private(set) var store: FixtureStore
    private(set) var client: NetRigClient
    let tokenProvider = DemoTokenProvider()
    private var inFlight: Task<Void, Never>?
    private var runGeneration = 0

    init() {
        let eventLog = InMemoryEventLog()
        let url = Self.fixturesURL()
        let loaded = (try? url.map { try FixtureStore(directory: $0) }) ?? FixtureStore(documents: [])
        self.log = eventLog
        self.store = loaded
        self.client = NetRigClient(configuration: AppModel.makeConfiguration(
            useMock: true,
            store: loaded,
            pinningMode: .disabled,
            log: eventLog,
            includeBodies: false
        ))
    }

    static func fixturesURL() -> URL? {
        Bundle.main.url(forResource: "Fixtures", withExtension: nil)
            ?? Bundle.main.resourceURL?.appending(path: "Fixtures")
    }

    static func openAPIURL() -> URL? {
        Bundle.main.url(forResource: "demo-openapi", withExtension: "json")
    }

    func cancelInFlight() {
        inFlight?.cancel()
    }

    func run<E: Endpoint>(
        _ endpoint: E,
        decode: Bool = true,
        useMock: Bool? = nil,
        pinningMode: PinningMode? = nil,
        extraInterceptors: [any Interceptor] = [],
        transport: (any Transport)? = nil
    ) async {
        inFlight?.cancel()
        runGeneration += 1
        let generation = runGeneration
        let mock = useMock ?? self.useMock
        let pin = pinningMode ?? self.pinningMode
        let work = Task { @MainActor in
            isRunning = true
            lastHeadline = "Sending…"
            lastDetail = "\(endpoint.method.rawValue) \(endpoint.path)  ·  \(endpoint.id)"
            defer {
                if generation == runGeneration {
                    isRunning = false
                }
            }
            client = NetRigClient(configuration: AppModel.makeConfiguration(
                useMock: mock,
                store: store,
                pinningMode: pin,
                log: log,
                includeBodies: includeBodies,
                extraInterceptors: extraInterceptors,
                transport: transport
            ))
            do {
                try Task.checkCancellation()
                if decode {
                    let value = try await client.send(endpoint)
                    guard generation == runGeneration else { return }
                    lastHeadline = "Decoded OK"
                    lastDetail = Self.describe(value)
                } else {
                    let response = try await client.sendRaw(endpoint)
                    guard generation == runGeneration else { return }
                    lastHeadline = "HTTP \(response.statusCode ?? 0)\(response.wasMocked ? "  ·  mocked" : "  ·  live")"
                    lastDetail = Self.prettyJSON(response.data)
                }
            } catch is CancellationError {
                guard generation == runGeneration else { return }
                lastHeadline = "Cancelled"
                lastDetail = "The Task that called send was cancelled."
            } catch {
                guard generation == runGeneration else { return }
                let mapped = NetRigError.from(error)
                if mapped.isCancellation {
                    lastHeadline = "Cancelled"
                    lastDetail = mapped.localizedDescription
                } else {
                    lastHeadline = "Failed"
                    lastDetail = mapped.localizedDescription
                }
            }
        }
        inFlight = work
        await work.value
        inFlight = nil
    }

    func runRaw<E: Endpoint>(
        _ endpoint: E,
        useMock: Bool? = nil,
        pinningMode: PinningMode? = nil,
        extraInterceptors: [any Interceptor] = [],
        transport: (any Transport)? = nil
    ) async {
        await run(
            endpoint,
            decode: false,
            useMock: useMock,
            pinningMode: pinningMode,
            extraInterceptors: extraInterceptors,
            transport: transport
        )
    }

    static func prettyJSON(_ data: Data) -> String {
        guard !data.isEmpty else { return "(empty body)" }
        if let object = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            return String(decoding: pretty, as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func describe<T>(_ value: T) -> String {
        String(describing: value)
    }

    static func makeConfiguration(
        useMock: Bool,
        store: FixtureStore,
        pinningMode: PinningMode,
        log: InMemoryEventLog,
        includeBodies: Bool,
        extraInterceptors: [any Interceptor] = [],
        transport: (any Transport)? = nil
    ) -> NetRigConfiguration {
        let observers: [any NetworkObserver] = [
            OSLogObserver(subsystem: "NetRig.Sample", category: "Network", level: includeBodies ? .debug : .info),
            log,
        ]
        let pinning = PinningPolicy(
            mode: pinningMode,
            pinsByHost: pinningMode == .disabled ? [:] : ["jsonplaceholder.typicode.com": [SPKIPin(sha256Base64: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")]]
        )
        let resolved: any Transport
        if let transport {
            resolved = transport
        } else if useMock {
            resolved = MockTransport(
                store: store,
                unmatched: .passthrough,
                passthrough: URLSessionTransport()
            )
        } else {
            resolved = URLSessionTransport(trust: pinning.mode == .disabled ? nil : TrustSessionDelegate(evaluator: SPKITrustEvaluator(policy: pinning)))
        }
        return NetRigConfiguration(
            baseURL: URL(string: "https://jsonplaceholder.typicode.com")!,
            defaultHeaders: ["X-Client": "NetRigSample"],
            interceptors: extraInterceptors,
            transport: resolved,
            pinning: pinning,
            observers: observers,
            logLevel: includeBodies ? .debug : .info,
            redactor: HeaderRedactor(includeBodies: includeBodies)
        )
    }
}
