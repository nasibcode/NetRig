import Foundation

public protocol Transport: Sendable {
    func perform(_ request: PreparedRequest) async throws -> NetworkResponse
}

public struct URLSessionTransport: Transport {
    private let session: URLSession

    public init(session: URLSession) {
        self.session = session
    }

    public init(configuration: URLSessionConfiguration = .ephemeral, trust: TrustSessionDelegate? = nil) {
        if let trust {
            self.session = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
        } else {
            self.session = URLSession(configuration: configuration)
        }
    }

    public func perform(_ request: PreparedRequest) async throws -> NetworkResponse {
        do {
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: request.urlRequest)
            return NetworkResponse(data: data, urlResponse: response)
        } catch {
            throw NetRigError.from(error)
        }
    }
}
