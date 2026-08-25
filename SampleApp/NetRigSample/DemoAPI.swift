import Foundation
import NetRig

struct Profile: Decodable, Sendable, Equatable, CustomStringConvertible {
    var id: Int
    var name: String
    var email: String
    var avatarURL: URL?

    var description: String {
        var lines = ["id: \(id)", "name: \(name)", "email: \(email)"]
        if let avatarURL {
            lines.append("avatarURL: \(avatarURL.absoluteString)")
        }
        return lines.joined(separator: "\n")
    }
}

struct Envelope<T: Decodable & Sendable>: Decodable, Sendable, CustomStringConvertible {
    var success: Bool
    var data: T
    var error: String?

    var description: String {
        """
        success: \(success)
        error: \(error ?? "nil")
        data:
        \(String(describing: data))
        """
    }
}

struct GetPlaceholderUser: Endpoint {
    typealias RequestBody = EmptyBody
    typealias Response = Profile
    var id: EndpointID { "jsonplaceholder.user.get" }
    var method: HTTPMethod { .get }
    var path: String { "/users/1" }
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

struct CreatedPost: Decodable, Sendable, CustomStringConvertible {
    var id: Int
    var title: String
    var body: String
    var userId: Int

    var description: String {
        "id: \(id)\ntitle: \(title)\nbody: \(body)\nuserId: \(userId)"
    }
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

struct ConfigurableEndpoint: Endpoint {
    typealias RequestBody = Data
    typealias Response = EmptyBody
    var id: EndpointID
    var method: HTTPMethod
    var path: String
    var headers: HTTPHeaders
    var body: Data
    var encoding: BodyEncoding
    var timeout: TimeInterval?
}

struct SlowDemo: Endpoint {
    typealias RequestBody = EmptyBody
    typealias Response = EmptyBody
    var id: EndpointID { "slow.demo.get" }
    var method: HTTPMethod { .get }
    var path: String { "/delay/3" }
}

struct AuthProbe: Endpoint {
    typealias RequestBody = EmptyBody
    typealias Response = EmptyBody
    var id: EndpointID { "auth.refresh.get" }
    var method: HTTPMethod { .get }
    var path: String { "/status/401" }
}

final class DemoTokenProvider: AuthTokenProviding, @unchecked Sendable {
    var token: String? = "expired-token"
    var refreshCount = 0

    func accessToken() async -> String? { token }

    func refresh() async throws -> String? {
        refreshCount += 1
        token = "refreshed-\(refreshCount)"
        return token
    }
}

struct ScriptedTransport: Transport {
    let responses: [NetworkResponse]
    private let indexBox = IndexBox()

    init(responses: [NetworkResponse]) {
        self.responses = responses
    }

    func perform(_ request: PreparedRequest) async throws -> NetworkResponse {
        let index = indexBox.next()
        if index < responses.count {
            return responses[index]
        }
        return responses.last ?? NetworkResponse(
            data: Data(),
            urlResponse: HTTPURLResponse(url: request.urlRequest.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        )
    }
}

private final class IndexBox: @unchecked Sendable {
    private var index = 0
    private let lock = NSLock()
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let current = index
        index += 1
        return current
    }
}

enum DemoHTTP {
    static func json(_ object: [String: Any], status: Int, url: URL = URL(string: "https://example.com")!) -> NetworkResponse {
        let data = try! JSONSerialization.data(withJSONObject: object)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        return NetworkResponse(data: data, urlResponse: response)
    }
}
