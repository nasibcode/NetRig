import Foundation
import Testing
@testable import NetRig
@testable import NetRigMock

struct Profile: Decodable, Sendable, Equatable {
    var id: Int
    var name: String
    var email: String
}

struct Envelope<T: Decodable & Equatable & Sendable>: Decodable, Equatable, Sendable {
    var success: Bool
    var data: T
    var error: String?
}

struct GetProfile: Endpoint {
    typealias RequestBody = EmptyBody
    typealias Response = Envelope<Profile>
    var id: EndpointID { "user.profile.get" }
    var method: HTTPMethod { .get }
    var path: String { "/users/1" }
}

struct CreatePostBody: Encodable, Sendable {
    var title: String
    var body: String
    var userId: Int
}

struct CreatedPost: Decodable, Sendable, Equatable {
    var id: Int
    var title: String
    var body: String
    var userId: Int
}

struct CreatePost: Endpoint {
    typealias RequestBody = CreatePostBody
    typealias Response = CreatedPost
    var id: EndpointID { "posts.create.post" }
    var method: HTTPMethod { .post }
    var path: String { "/posts" }
    var body: CreatePostBody
    var encoding: BodyEncoding { .json }
}

struct ServiceUnavailable: Endpoint {
    typealias RequestBody = EmptyBody
    typealias Response = Envelope<Profile>
    var id: EndpointID { "orders.retry.get" }
    var method: HTTPMethod { .get }
    var path: String { "/status/503" }
    var retryPolicy: RetryPolicy? { RetryPolicy(maxAttempts: 2, baseDelay: .milliseconds(1), jitter: 0) }
}

private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func fixtureDirectory() throws -> URL {
    let url = repoRoot().appending(path: "Fixtures")
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw NetRigError.fixture("Missing Fixtures at \(url.path)")
    }
    return url
}

private func catalogDirectory() -> URL {
    repoRoot().appending(path: "Catalog")
}

@Test func encoderJSONPOST() throws {
    let encoder = RequestEncoder()
    let prepared = try encoder.encode(
        CreatePost(body: .init(title: "Hi", body: "There", userId: 1)),
        baseURL: URL(string: "https://example.com")!,
        defaultHeaders: ["X-App": "NetRig"],
        timeout: 15
    )
    #expect(prepared.urlRequest.httpMethod == "POST")
    #expect(prepared.urlRequest.value(forHTTPHeaderField: "X-App") == "NetRig")
    #expect(prepared.urlRequest.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let body = try #require(prepared.urlRequest.httpBody)
    let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(object["user_id"] as? Int == 1)
    #expect(object["userId"] == nil)
}

@Test func encoderJSONIdentityKeys() throws {
    let encoder = RequestEncoder(keyMapping: .identity)
    let prepared = try encoder.encode(
        CreatePost(body: .init(title: "Hi", body: "There", userId: 1)),
        baseURL: URL(string: "https://example.com")!,
        defaultHeaders: HTTPHeaders(),
        timeout: 15
    )
    let body = try #require(prepared.urlRequest.httpBody)
    let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(object["userId"] as? Int == 1)
    #expect(object["user_id"] == nil)
}

@Test func decoderRespectsKeyMapping() throws {
    struct UserID: Decodable { var userId: Int }
    let snake = Data(#"{"user_id":9}"#.utf8)
    let camel = Data(#"{"userId":9}"#.utf8)
    let snakeCoder = RequestEncoder(keyMapping: .snakeCase)
    let identityCoder = RequestEncoder(keyMapping: .identity)
    #expect(try snakeCoder.jsonDecoder.decode(UserID.self, from: snake).userId == 9)
    #expect(try identityCoder.jsonDecoder.decode(UserID.self, from: camel).userId == 9)
    #expect(throws: DecodingError.self) {
        try identityCoder.jsonDecoder.decode(UserID.self, from: snake)
    }
}

@Test func encoderGETHasNoBody() throws {
    let encoder = RequestEncoder()
    let prepared = try encoder.encode(
        GetProfile(),
        baseURL: URL(string: "https://example.com/v1")!,
        defaultHeaders: HTTPHeaders(),
        timeout: 15
    )
    #expect(prepared.urlRequest.httpMethod == "GET")
    #expect(prepared.urlRequest.httpBody == nil)
    #expect(prepared.urlRequest.url?.absoluteString.hasSuffix("/users/1") == true)
}

@Test func redactorStripsAuthorization() {
    let redactor = HeaderRedactor()
    let result = redactor.redact(["Authorization": "Bearer secret", "Accept": "application/json"])
    #expect(result["Authorization"] == "<redacted>")
    #expect(result["Accept"] == "application/json")
}

@Test func retryDecisionSkipsNonIdempotent() {
    let interceptor = RetryInterceptor(sleeper: { _ in })
    let policy = RetryPolicy(maxAttempts: 3, retryNonIdempotent: false)
    let request = PreparedRequest(
        urlRequest: URLRequest(url: URL(string: "https://example.com/posts")!),
        endpointID: "posts.create.post",
        method: .post,
        path: "/posts",
        retryPolicy: policy
    )
    let decision = interceptor.decide(status: 503, error: nil, request: request, policy: policy, attempt: 1, retryAfter: nil)
    #expect(decision == .doNotRetry)
}

@Test func retryDecisionRetriesGET() {
    let interceptor = RetryInterceptor(sleeper: { _ in })
    let policy = RetryPolicy(maxAttempts: 3, baseDelay: .milliseconds(1), jitter: 0)
    let request = PreparedRequest(
        urlRequest: URLRequest(url: URL(string: "https://example.com/x")!),
        endpointID: "orders.retry.get",
        method: .get,
        path: "/x",
        retryPolicy: policy
    )
    let decision = interceptor.decide(status: 503, error: nil, request: request, policy: policy, attempt: 1, retryAfter: .seconds(2))
    #expect(decision == .retry(after: .seconds(2)))
}

@Test func retryDecisionCancelOnCancellation() {
    let interceptor = RetryInterceptor(sleeper: { _ in })
    let request = PreparedRequest(
        urlRequest: URLRequest(url: URL(string: "https://example.com/x")!),
        endpointID: "slow.demo.get",
        method: .get,
        path: "/x"
    )
    let decision = interceptor.decide(status: nil, error: .cancelled, request: request, policy: .default, attempt: 1, retryAfter: nil)
    #expect(decision == .cancel)
}

@Test func retryDecisionDoesNotRetryAuthOrPinning() {
    let interceptor = RetryInterceptor(sleeper: { _ in })
    let request = PreparedRequest(
        urlRequest: URLRequest(url: URL(string: "https://example.com/x")!),
        endpointID: "auth.refresh.get",
        method: .get,
        path: "/x"
    )
    #expect(interceptor.decide(status: nil, error: .stillUnauthorized(body: Data()), request: request, policy: .default, attempt: 1, retryAfter: nil) == .doNotRetry)
    #expect(interceptor.decide(status: nil, error: .refreshReturnedNil, request: request, policy: .default, attempt: 1, retryAfter: nil) == .doNotRetry)
    #expect(interceptor.decide(status: nil, error: .pinning("host"), request: request, policy: .default, attempt: 1, retryAfter: nil) == .doNotRetry)
}

@Test func whitelistSkipsInterceptor() async throws {
    final class Flag: @unchecked Sendable {
        var value = false
    }
    struct MarkerInterceptor: Interceptor {
        var id: InterceptorID = "marker"
        let flag: Flag
        func intercept(_ request: PreparedRequest, next: Next) async throws -> NetworkResponse {
            flag.value = true
            return try await next(request)
        }
    }

    let store = try FixtureStore(directory: fixtureDirectory())
    let flag = Flag()
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://jsonplaceholder.typicode.com")!,
            interceptors: [MarkerInterceptor(flag: flag)],
            transport: MockTransport(store: store)
        )
    )
    struct Excluded: Endpoint {
        typealias RequestBody = EmptyBody
        typealias Response = Envelope<Profile>
        var id: EndpointID { "user.profile.get" }
        var method: HTTPMethod { .get }
        var path: String { "/users/1" }
        var excludeInterceptorIDs: Set<InterceptorID> { ["marker"] }
    }
    _ = try await client.send(Excluded())
    #expect(flag.value == false)
}

@Test func headerInterceptorInjects() async throws {
    final class Box: @unchecked Sendable {
        var seen: String?
    }
    let store = try FixtureStore(directory: fixtureDirectory())
    struct Capture: Transport {
        let inner: MockTransport
        let box: Box
        func perform(_ request: PreparedRequest) async throws -> NetworkResponse {
            box.seen = request.urlRequest.value(forHTTPHeaderField: "X-Common")
            return try await inner.perform(request)
        }
    }
    let box = Box()
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://jsonplaceholder.typicode.com")!,
            interceptors: [HeaderInterceptor(headers: ["X-Common": "1"])],
            transport: Capture(inner: MockTransport(store: store), box: box)
        )
    )
    _ = try await client.send(GetProfile())
    #expect(box.seen == "1")
}

@Test func mockResolvesSharedFragments() async throws {
    let store = try FixtureStore(directory: fixtureDirectory())
    let client = NetRigClient(
        configuration: .mocked(
            baseURL: URL(string: "https://jsonplaceholder.typicode.com")!,
            store: store
        )
    )
    let profile = try await client.send(GetProfile())
    #expect(profile.success)
    #expect(profile.data.email == "ada@example.com")
}

@Test func mockCreatePost() async throws {
    let store = try FixtureStore(directory: fixtureDirectory())
    let client = NetRigClient(
        configuration: .mocked(
            baseURL: URL(string: "https://jsonplaceholder.typicode.com")!,
            store: store
        )
    )
    let created = try await client.send(CreatePost(body: .init(title: "NetRig", body: "Created from mock", userId: 1)))
    #expect(created.id == 101)
}

@Test func unmatchedMockFails() async {
    let store = FixtureStore(documents: [])
    let client = NetRigClient(
        configuration: .mocked(
            baseURL: URL(string: "https://example.com")!,
            store: store
        )
    )
    await #expect(throws: NetRigError.self) {
        _ = try await client.send(GetProfile())
    }
}

@Test func fixtureIndexFindsSharedUser() throws {
    let index = try FixtureIndex.build(directory: fixtureDirectory())
    #expect(index.sharedFragments.contains("_shared/user.json"))
    let reuse = index.bestReuse(for: ["id": 1, "name": "Ada", "email": "a@b.c"])
    #expect(reuse.fragment == "_shared/user.json")
}

@Test func sampleSourceReadsOpenAPIExample() throws {
    let url = catalogDirectory().appending(path: "demo-openapi.json")
    let data = try Data(contentsOf: url)
    let example = try SampleSource.extract(data: data, filename: "demo-openapi.json", preferredPath: "/users/1", preferredMethod: "GET")
    #expect(example.kind == .openapi)
    let object = example.body.value as? [String: Any]
    #expect(object?["success"] as? Bool == true)
}

@Test func sampleSourcePrefersAttachmentOverNothing() throws {
    let json = Data(#"{ "hello": true }"#.utf8)
    #expect(SampleSource.classify(json) == .rawJSON)
}

@Test func composeFixtureReusesEnvelope() throws {
    let index = try FixtureIndex.build(directory: fixtureDirectory())
    let example = ExtractedExample(
        kind: .rawJSON,
        path: "/users/1",
        method: "GET",
        status: 200,
        body: AnySendableJSON([
            "success": true,
            "data": ["id": 1, "name": "Ada", "email": "ada@example.com", "avatarURL": "https://cdn.example/ada.png"],
            "error": NSNull(),
        ]),
        sourceDescription: "test"
    )
    let document = SampleSource.composeFixture(endpointID: "user.profile.get", example: example, index: index)
    let body = document["body"] as? [String: Any]
    #expect(body?["$envelope"] as? String == "_shared/envelope.json")
}

@Test func pinningDisabledPerformsDefault() async {
    let evaluator = SPKITrustEvaluator(policy: .disabled)
    let space = URLProtectionSpace(host: "example.com", port: 443, protocol: "https", realm: nil, authenticationMethod: NSURLAuthenticationMethodServerTrust)
    let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: ChallengeStub())
    let result = evaluator.evaluate(challenge)
    switch result {
    case .performDefault:
        break
    default:
        Issue.record("Expected default handling when no server trust is present")
    }
}

@Test func authRefreshCoalesces() async throws {
    actor Counter {
        var value = 0
        func increment() { value += 1 }
        func get() -> Int { value }
    }
    struct Provider: AuthTokenProviding {
        let counter: Counter
        func accessToken() async -> String? { "old" }
        func refresh() async throws -> String? {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(20))
            return "new"
        }
    }
    let counter = Counter()
    let gate = AuthRefreshGate()
    let provider = Provider(counter: counter)
    async let a = gate.refresh(provider)
    async let b = gate.refresh(provider)
    _ = try await (a, b)
    #expect(await counter.get() == 1)
}

@Test func authRefreshCancelDoesNotStartSecondRefresh() async throws {
    actor Counter {
        var value = 0
        func increment() { value += 1 }
        func get() -> Int { value }
    }
    struct Provider: AuthTokenProviding {
        let counter: Counter
        func accessToken() async -> String? { "old" }
        func refresh() async throws -> String? {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(80))
            return "new"
        }
    }
    let counter = Counter()
    let gate = AuthRefreshGate()
    let provider = Provider(counter: counter)
    let first = Task { try await gate.refresh(provider) }
    try await Task.sleep(for: .milliseconds(30))
    first.cancel()
    let token = try await gate.refresh(provider)
    _ = try? await first.value
    #expect(token == "new")
    #expect(await counter.get() == 1)
}

struct GetPlaceholderUser: Endpoint {
    typealias RequestBody = EmptyBody
    typealias Response = Profile
    var id: EndpointID { "jsonplaceholder.user.get" }
    var method: HTTPMethod { .get }
    var path: String { "/users/1" }
}

struct AuthProbe: Endpoint {
    typealias RequestBody = EmptyBody
    typealias Response = EmptyBody
    var id: EndpointID { "auth.refresh.get" }
    var method: HTTPMethod { .get }
    var path: String { "/status/401" }
}

struct AuthErrorBody: Decodable, Equatable {
    var code: String
    var message: String
}

struct OrdersErrorBody: Decodable, Equatable {
    var error: String
}

struct SlowOK: Decodable, Equatable {
    var ok: Bool
}

private struct CatalogFile: Decodable {
    var endpoints: [CatalogRow]
    struct CatalogRow: Decodable {
        var id: String
        var method: String
        var path: String
        var fixture: String
    }
}

@Test func catalogIDsMatchFixturesAndFiles() throws {
    let catalogURL = catalogDirectory().appending(path: "endpoints.json")
    let catalog = try JSONDecoder().decode(CatalogFile.self, from: Data(contentsOf: catalogURL))
    let store = try FixtureStore(directory: fixtureDirectory())
    let catalogIDs = Set(catalog.endpoints.map(\.id))
    let fixtureIDs = Set(store.documents.map(\.endpointID.rawValue))
    #expect(catalogIDs == fixtureIDs)
    for row in catalog.endpoints {
        let doc = try #require(store.documents.first { $0.endpointID.rawValue == row.id })
        #expect(doc.match.method?.rawValue == row.method)
        #expect(doc.match.path == row.path)
        #expect(row.fixture == "Fixtures/\(row.id).json")
    }
}

@Test func fixtureIndexMatchesStore() throws {
    let built = try FixtureIndex.build(directory: fixtureDirectory())
    let url = catalogDirectory().appending(path: "fixture-index.json")
    let decoded = try JSONDecoder().decode(FixtureIndex.self, from: Data(contentsOf: url))
    #expect(decoded == built)
}

@Test func everyFixtureBodyDecodes() throws {
    let store = try FixtureStore(directory: fixtureDirectory())
    let decoder = RequestEncoder().jsonDecoder
    #expect(store.documents.count == 6)
    for document in store.documents {
        switch document.endpointID.rawValue {
        case "user.profile.get":
            let value = try decoder.decode(Envelope<Profile>.self, from: document.body.data)
            #expect(value.data.email == "ada@example.com")
        case "jsonplaceholder.user.get":
            let value = try decoder.decode(Profile.self, from: document.body.data)
            #expect(value.name == "Ada Lovelace")
        case "posts.create.post":
            let value = try decoder.decode(CreatedPost.self, from: document.body.data)
            #expect(value.id == 101)
        case "auth.refresh.get":
            let value = try decoder.decode(AuthErrorBody.self, from: document.body.data)
            #expect(value.code == "unauthorized")
        case "orders.retry.get":
            let value = try decoder.decode(OrdersErrorBody.self, from: document.body.data)
            #expect(value.error == "unavailable")
        case "slow.demo.get":
            let value = try decoder.decode(SlowOK.self, from: document.body.data)
            #expect(value.ok)
        default:
            Issue.record("No decode mapping for \(document.endpointID)")
        }
    }
}

private func jsonResponse(status: Int, json: String) -> NetworkResponse {
    let url = URL(string: "https://example.com/x")!
    let http = HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json"]
    )!
    return NetworkResponse(data: Data(json.utf8), urlResponse: http)
}

private final class ScriptIndex: @unchecked Sendable {
    var value = 0
}

private struct ScriptedTransport: Transport {
    let responses: [NetworkResponse]
    let index = ScriptIndex()

    func perform(_ request: PreparedRequest) async throws -> NetworkResponse {
        let i = index.value
        index.value += 1
        if i < responses.count { return responses[i] }
        return responses[responses.count - 1]
    }
}

private struct StaticTokenProvider: AuthTokenProviding {
    var token: String? = "expired"
    var refreshValue: String?
    var shouldThrow = false

    func accessToken() async -> String? { token }

    func refresh() async throws -> String? {
        if shouldThrow { throw RefreshBoom() }
        return refreshValue
    }
}

private struct RefreshBoom: Error {}

@Test func authRefreshSucceedsOnRetry() async throws {
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://example.com")!,
            interceptors: [AuthInterceptor(provider: StaticTokenProvider(refreshValue: "new"))],
            transport: ScriptedTransport(responses: [
                jsonResponse(status: 401, json: #"{"ok":false}"#),
                jsonResponse(status: 200, json: #"{"ok":true}"#),
            ])
        )
    )
    _ = try await client.send(AuthProbe())
}

@Test func authRefreshReturnedNil() async {
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://example.com")!,
            interceptors: [AuthInterceptor(provider: StaticTokenProvider(refreshValue: nil))],
            transport: ScriptedTransport(responses: [jsonResponse(status: 401, json: #"{"ok":false}"#)])
        )
    )
    await #expect(throws: NetRigError.refreshReturnedNil) {
        _ = try await client.send(AuthProbe())
    }
}

@Test func authRefreshFailed() async {
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://example.com")!,
            interceptors: [AuthInterceptor(provider: StaticTokenProvider(shouldThrow: true))],
            transport: ScriptedTransport(responses: [jsonResponse(status: 401, json: #"{"ok":false}"#)])
        )
    )
    do {
        _ = try await client.send(AuthProbe())
        Issue.record("Expected refreshFailed")
    } catch let error as NetRigError {
        guard case .refreshFailed = error else {
            Issue.record("Expected refreshFailed, got \(error)")
            return
        }
    } catch {
        Issue.record("Expected NetRigError, got \(error)")
    }
}

@Test func authStillUnauthorizedAfterRefresh() async throws {
    let store = try FixtureStore(directory: fixtureDirectory())
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://example.com")!,
            interceptors: [AuthInterceptor(provider: StaticTokenProvider(refreshValue: "new"))],
            transport: MockTransport(store: store)
        )
    )
    do {
        _ = try await client.send(AuthProbe())
        Issue.record("Expected stillUnauthorized")
    } catch let error as NetRigError {
        guard case .stillUnauthorized = error else {
            Issue.record("Expected stillUnauthorized, got \(error)")
            return
        }
    }
}

@Test func cancelInflightMock() async {
    let store = try! FixtureStore(directory: try! fixtureDirectory())
    let client = NetRigClient(
        configuration: .mocked(
            baseURL: URL(string: "https://httpbin.org")!,
            store: store
        )
    )
    struct Slow: Endpoint {
        typealias RequestBody = EmptyBody
        typealias Response = EmptyBody
        var id: EndpointID { "slow.demo.get" }
        var method: HTTPMethod { .get }
        var path: String { "/delay/3" }
    }
    let task = Task {
        try await client.send(Slow())
    }
    task.cancel()
    do {
        _ = try await task.value
        Issue.record("Expected cancellation")
    } catch {
        let mapped = NetRigError.from(error)
        #expect(mapped == .cancelled || Task.isCancelled)
    }
}

private final class ChallengeStub: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) {}
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) {}
}

@Test func retryRecoversAfter503UsingInterceptorPolicy() async throws {
    struct RetryUser: Endpoint {
        typealias RequestBody = EmptyBody
        typealias Response = Profile
        var id: EndpointID { "jsonplaceholder.user.get" }
        var method: HTTPMethod { .get }
        var path: String { "/users/1" }
    }
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://example.com")!,
            interceptors: [RetryInterceptor(policy: RetryPolicy(maxAttempts: 3, baseDelay: .milliseconds(1), jitter: 0), sleeper: { _ in })],
            transport: ScriptedTransport(responses: [
                jsonResponse(status: 503, json: #"{"error":"unavailable"}"#),
                jsonResponse(status: 200, json: #"{"id":1,"name":"Recovered","email":"ok@example.com"}"#),
            ])
        )
    )
    let user = try await client.send(RetryUser())
    #expect(user.name == "Recovered")
}

@Test func interceptorMaxAttemptsUsedWhenEndpointOmitsPolicy() async throws {
    struct Always503: Endpoint {
        typealias RequestBody = EmptyBody
        typealias Response = EmptyBody
        var id: EndpointID { "orders.retry.get" }
        var method: HTTPMethod { .get }
        var path: String { "/status/503" }
    }
    let transport = ScriptedTransport(responses: [
        jsonResponse(status: 503, json: #"{"error":"unavailable"}"#),
    ])
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://example.com")!,
            interceptors: [RetryInterceptor(policy: RetryPolicy(maxAttempts: 2, baseDelay: .milliseconds(1), jitter: 0), sleeper: { _ in })],
            transport: transport
        )
    )
    _ = try? await client.sendRaw(Always503())
    #expect(transport.index.value == 2)
}

@Test func endpointRetryPolicyOverridesInterceptor() async throws {
    struct Once: Endpoint {
        typealias RequestBody = EmptyBody
        typealias Response = EmptyBody
        var id: EndpointID { "orders.retry.get" }
        var method: HTTPMethod { .get }
        var path: String { "/status/503" }
        var retryPolicy: RetryPolicy? { RetryPolicy(maxAttempts: 1, baseDelay: .milliseconds(1), jitter: 0) }
    }
    let transport = ScriptedTransport(responses: [
        jsonResponse(status: 503, json: #"{"error":"unavailable"}"#),
    ])
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://example.com")!,
            interceptors: [RetryInterceptor(policy: RetryPolicy(maxAttempts: 5, baseDelay: .milliseconds(1), jitter: 0), sleeper: { _ in })],
            transport: transport
        )
    )
    _ = try? await client.sendRaw(Once())
    #expect(transport.index.value == 1)
}

@Test func retryDoesNotReplayAuthFailure() async throws {
    final class CountingProvider: AuthTokenProviding, @unchecked Sendable {
        var refreshCount = 0
        func accessToken() async -> String? { "expired" }
        func refresh() async throws -> String? {
            refreshCount += 1
            return "new"
        }
    }
    let provider = CountingProvider()
    let transport = ScriptedTransport(responses: [
        jsonResponse(status: 401, json: #"{"ok":false}"#),
    ])
    let client = NetRigClient(
        configuration: NetRigConfiguration(
            baseURL: URL(string: "https://example.com")!,
            interceptors: [
                RetryInterceptor(policy: RetryPolicy(maxAttempts: 3, baseDelay: .milliseconds(1), jitter: 0), sleeper: { _ in }),
                AuthInterceptor(provider: provider),
            ],
            transport: transport
        )
    )
    do {
        _ = try await client.send(AuthProbe())
        Issue.record("Expected stillUnauthorized")
    } catch let error as NetRigError {
        guard case .stillUnauthorized = error else {
            Issue.record("Expected stillUnauthorized, got \(error)")
            return
        }
    }
    #expect(provider.refreshCount == 1)
    #expect(transport.index.value == 2)
}

@Test func pinningMismatchMapsToPinningErrorNotCancel() {
    let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
    let mapped = URLSessionTransport.mapSessionError(cancelled, mismatchHost: "api.example.com")
    #expect(mapped == .pinning("SPKI pin mismatch for api.example.com"))
    #expect(NetRigError.from(cancelled) == .cancelled)
}

@Test func spkiHashMatchesRFC7469OpenSSL() throws {
    let pem = """
    -----BEGIN CERTIFICATE-----
    MIIDDTCCAfWgAwIBAgIUSB3o3we7B1TCHrrZWzrZAz4qZ0kwDQYJKoZIhvcNAQEL
    BQAwFjEUMBIGA1UEAwwLbmV0cmlnLnRlc3QwHhcNMjYwODI1MTEyNjE2WhcNMjYw
    ODI2MTEyNjE2WjAWMRQwEgYDVQQDDAtuZXRyaWcudGVzdDCCASIwDQYJKoZIhvcN
    AQEBBQADggEPADCCAQoCggEBAIzGQl6YvMTpYAUlok0kDT1oZPjZo4lIcGkkVqVn
    Lx1WmT8IlJiTSThQ+948gSWQDZcDe7JiQQkvnNGxrnjhUoiuFvQuZIVY7fd9yPml
    ylLkz2uGEIlP6inHvzz98Az3XUmZfv84WYC3pftkkdo7PrJo0vGam0UdonhzSGDI
    C8E1g8BQrxtoV6F5Zc8kOVDrgrtgfS9oGAWcTiF2+VSRGLmIQvczQCBurZTuYiYC
    o6cHSCm4VvoN/bboaEJN/YAl1SHL2wzNOHxVPr7STcjqFD5xH67ciqV4EA6VcK+j
    rxUvtEbz7/oxx3PZIz9wuRodow9AP4W9vKg71W5/LpfjXrkCAwEAAaNTMFEwHQYD
    VR0OBBYEFBkP3YkcoQqeHo9JskWGGgPK7xKbMB8GA1UdIwQYMBaAFBkP3YkcoQqe
    Ho9JskWGGgPK7xKbMA8GA1UdEwEB/wQFMAMBAf8wDQYJKoZIhvcNAQELBQADggEB
    AGeHvom0iJfx1BqWsqh1maSVddrk3KodutTCmRlR97R3zfUZifxAs8TisWbW46EA
    ZsPHHYr3H9r/zncqYgraKFXN+sEiOeYDLTaWWu4p086gHGTeezG46uVh9tIAGXpQ
    +C8fXLFaI+FiZ8R2Ua+9aWvayfB1hT34/swKsKp6HYqdjKPoW+T5ty5f/jeKUcyO
    0I8RmsAyhbZLL8sFajX7aaMasxDrlMtpFZogNjWeZNVGtCDtuPcRvY6xwgP0m6Ic
    yE1ilwCk/jpeZNeZ6wqVivXxa5Ulj1l0ojqoWCmoleuuVAt8Ot/2j1P0dyPZIJQs
    VhI62JB+aFcpQZ7dYq4Xwdc=
    -----END CERTIFICATE-----
    """
    let pemLines = pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-") }.joined()
    let der = try #require(Data(base64Encoded: pemLines, options: [.ignoreUnknownCharacters]))
    let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData))
    let pin = try #require(SPKIPin(certificate: certificate))
    #expect(pin.sha256Base64 == "dAoNjVFAQX8Li3YH34kpVJCXwcWthKLp87assuUtPHA=")
    let extracted = try #require(CertificateSPKI.extractSPKI(fromCertificateDER: der))
    #expect(SPKIPin(spkiDER: extracted).sha256Base64 == pin.sha256Base64)
}
