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

    /// `spkiDER` must be the SubjectPublicKeyInfo DER (RFC 7469 `pin-sha256`), not raw `SecKey` bytes.
    public init(spkiDER: Data) {
        sha256Base64 = Data(SHA256.hash(data: spkiDER)).base64EncodedString()
    }

    public init?(certificate: SecCertificate) {
        guard let value = CertificateSPKI.sha256Base64(from: certificate) else { return nil }
        sha256Base64 = value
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

enum AuthChallengeCompletion {
    static func apply(
        _ result: ChallengeResult,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) -> String? {
        switch result {
        case .useCredential(let credential):
            completionHandler(.useCredential, credential)
            return nil
        case .performDefault:
            completionHandler(.performDefaultHandling, nil)
            return nil
        case .cancel:
            completionHandler(.cancelAuthenticationChallenge, nil)
            return nil
        case .pinningMismatch(let host):
            completionHandler(.cancelAuthenticationChallenge, nil)
            return host
        }
    }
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
        return chain.compactMap { CertificateSPKI.sha256Base64(from: $0) }
    }
}

enum CertificateSPKI {
    static func sha256Base64(from certificate: SecCertificate) -> String? {
        guard let der = SecCertificateCopyData(certificate) as Data?,
              let spki = extractSPKI(fromCertificateDER: der) else { return nil }
        return Data(SHA256.hash(data: spki)).base64EncodedString()
    }

    static func extractSPKI(fromCertificateDER data: Data) -> Data? {
        guard let certificate = DER.next(data), certificate.tag == 0x30 else { return nil }
        guard let tbs = DER.next(certificate.content), tbs.tag == 0x30 else { return nil }
        var body = tbs.content

        if DER.peekTag(body) == 0xA0 {
            guard let version = DER.next(body) else { return nil }
            body = version.rest
        }
        guard let serial = DER.next(body) else { return nil }
        body = serial.rest
        guard let signature = DER.next(body), signature.tag == 0x30 else { return nil }
        body = signature.rest
        guard let issuer = DER.next(body), issuer.tag == 0x30 else { return nil }
        body = issuer.rest
        guard let validity = DER.next(body), validity.tag == 0x30 else { return nil }
        body = validity.rest
        guard let subject = DER.next(body), subject.tag == 0x30 else { return nil }
        body = subject.rest
        guard let spki = DER.next(body), spki.tag == 0x30 else { return nil }
        return spki.full
    }
}

private enum DER {
    struct Element {
        var tag: UInt8
        var content: Data
        var full: Data
        var rest: Data
    }

    static func peekTag(_ data: Data) -> UInt8? {
        data.first
    }

    static func next(_ data: Data) -> Element? {
        guard data.count >= 2 else { return nil }
        var offset = 0
        let tag = data[offset]
        offset += 1
        let lengthByte = data[offset]
        offset += 1
        let length: Int
        if lengthByte & 0x80 == 0 {
            length = Int(lengthByte)
        } else {
            let count = Int(lengthByte & 0x7F)
            guard count > 0, count <= 8, offset + count <= data.count else { return nil }
            var value = 0
            for _ in 0..<count {
                value = (value << 8) | Int(data[offset])
                offset += 1
            }
            length = value
        }
        guard offset + length <= data.count else { return nil }
        let full = data.subdata(in: 0..<(offset + length))
        let content = data.subdata(in: offset..<(offset + length))
        let rest = data.subdata(in: (offset + length)..<data.count)
        return Element(tag: tag, content: content, full: full, rest: rest)
    }
}

public final class TrustSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    public let evaluator: any TrustEvaluating
    private let lock = NSLock()
    private var mismatchHost: String?

    public init(evaluator: any TrustEvaluating) {
        self.evaluator = evaluator
    }

    public func consumeMismatchHost() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let host = mismatchHost
        mismatchHost = nil
        return host
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        record(AuthChallengeCompletion.apply(evaluator.evaluate(challenge), completionHandler: completionHandler))
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        record(AuthChallengeCompletion.apply(evaluator.evaluate(challenge), completionHandler: completionHandler))
    }

    private func record(_ host: String?) {
        guard let host else { return }
        lock.lock()
        mismatchHost = host
        lock.unlock()
    }
}

final class PinningCallDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let evaluator: any TrustEvaluating
    private let lock = NSLock()
    private var mismatchHost: String?

    init(evaluator: any TrustEvaluating) {
        self.evaluator = evaluator
    }

    func consumeMismatchHost() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let host = mismatchHost
        mismatchHost = nil
        return host
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if let host = AuthChallengeCompletion.apply(evaluator.evaluate(challenge), completionHandler: completionHandler) {
            lock.lock()
            mismatchHost = host
            lock.unlock()
        }
    }
}
