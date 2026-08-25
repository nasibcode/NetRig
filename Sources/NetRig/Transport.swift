import Foundation

public protocol Transport: Sendable {
    func perform(_ request: PreparedRequest) async throws -> NetworkResponse
}

public struct URLSessionTransport: Transport {
    private let session: URLSession
    private let evaluator: (any TrustEvaluating)?
    private let lifetime: SessionLifetime

    public init(session: URLSession, evaluator: (any TrustEvaluating)? = nil) {
        self.session = session
        self.evaluator = evaluator
        self.lifetime = SessionLifetime(session: session, owns: false)
    }

    public init(configuration: URLSessionConfiguration = .ephemeral, trust: TrustSessionDelegate? = nil) {
        self.evaluator = trust?.evaluator
        let session: URLSession
        if let trust {
            session = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
        } else {
            session = URLSession(configuration: configuration)
        }
        self.session = session
        self.lifetime = SessionLifetime(session: session, owns: true)
    }

    public func perform(_ request: PreparedRequest) async throws -> NetworkResponse {
        do {
            try Task.checkCancellation()
            if let evaluator {
                let pinning = PinningCallDelegate(evaluator: evaluator)
                do {
                    let (data, response) = try await session.data(for: request.urlRequest, delegate: pinning)
                    return NetworkResponse(data: data, urlResponse: response)
                } catch {
                    throw Self.mapSessionError(error, mismatchHost: pinning.consumeMismatchHost())
                }
            }
            let (data, response) = try await session.data(for: request.urlRequest)
            return NetworkResponse(data: data, urlResponse: response)
        } catch let error as NetRigError {
            throw error
        } catch {
            throw NetRigError.from(error)
        }
    }

    static func mapSessionError(_ error: Error, mismatchHost: String?) -> NetRigError {
        if let mismatchHost {
            return .pinning("SPKI pin mismatch for \(mismatchHost)")
        }
        return NetRigError.from(error)
    }
}

private final class SessionLifetime: @unchecked Sendable {
    let session: URLSession
    let owns: Bool

    init(session: URLSession, owns: Bool) {
        self.session = session
        self.owns = owns
    }

    deinit {
        if owns {
            session.invalidateAndCancel()
        }
    }
}
