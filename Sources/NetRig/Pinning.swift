import CryptoKit
import Foundation
import Security

public enum PinningMode: String, Sendable, Equatable, Hashable {
    case disabled
    case reportOnly
    case enforced
}

public struct SPKIPin: Sendable, Hashable {
    public var sha256Base64: String

    public init(sha256Base64: String) {
        self.sha256Base64 = sha256Base64
    }

    public init(publicKeyData: Data) {
        sha256Base64 = Data(SHA256.hash(data: publicKeyData)).base64EncodedString()
    }
}

public struct PinningPolicy: Sendable, Equatable {
    public var mode: PinningMode
    public var pinsByHost: [String: [SPKIPin]]
    public var includeSubdomains: Bool

    public static let disabled = PinningPolicy(mode: .disabled, pinsByHost: [:], includeSubdomains: true)

    public init(mode: PinningMode = .disabled, pinsByHost: [String: [SPKIPin]] = [:], includeSubdomains: Bool = true) {
        self.mode = mode
        self.pinsByHost = pinsByHost
        self.includeSubdomains = includeSubdomains
    }

    public func pins(for host: String) -> [SPKIPin] {
        if let exact = pinsByHost[host] { return exact }
        guard includeSubdomains else { return [] }
        let parts = host.split(separator: ".")
        guard parts.count > 2 else { return [] }
        for index in 1..<parts.count - 1 {
            let candidate = parts[index...].joined(separator: ".")
            if let pins = pinsByHost[candidate] { return pins }
        }
        return []
    }
}

public enum ChallengeResult: Sendable {
    case useCredential(URLCredential)
    case performDefault
    case cancel
    case pinningMismatch(host: String)
}

public protocol TrustEvaluating: Sendable {
    func evaluate(_ challenge: URLAuthenticationChallenge) -> ChallengeResult
}

public struct SPKITrustEvaluator: TrustEvaluating {
    public var policy: PinningPolicy

    public init(policy: PinningPolicy) {
        self.policy = policy
    }

    public func evaluate(_ challenge: URLAuthenticationChallenge) -> ChallengeResult {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return .performDefault
        }

        let host = challenge.protectionSpace.host
        let pins = policy.pins(for: host)
        if policy.mode == .disabled || pins.isEmpty {
            return .performDefault
        }

        var error: CFError?
        let trusted = SecTrustEvaluateWithError(trust, &error)
        guard trusted else {
            return policy.mode == .enforced ? .cancel : .performDefault
        }

        let matched = spkiHashes(from: trust).contains { hash in
            pins.contains { $0.sha256Base64 == hash }
        }

        if matched {
            return .useCredential(URLCredential(trust: trust))
        }

        if policy.mode == .enforced {
            return .pinningMismatch(host: host)
        }
        return .useCredential(URLCredential(trust: trust))
    }

    public func spkiHashes(from trust: SecTrust) -> [String] {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] else { return [] }
        return chain.compactMap { certificate in
            guard let key = SecCertificateCopyKey(certificate),
                  let data = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
                return nil
            }
            return Data(SHA256.hash(data: data)).base64EncodedString()
        }
    }
}

public final class TrustSessionDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let evaluator: any TrustEvaluating
    public private(set) var lastMismatchHost: String?

    public init(evaluator: any TrustEvaluating) {
        self.evaluator = evaluator
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let result = evaluator.evaluate(challenge)
        switch result {
        case .useCredential(let credential):
            completionHandler(.useCredential, credential)
        case .performDefault:
            completionHandler(.performDefaultHandling, nil)
        case .cancel:
            completionHandler(.cancelAuthenticationChallenge, nil)
        case .pinningMismatch(let host):
            lastMismatchHost = host
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
