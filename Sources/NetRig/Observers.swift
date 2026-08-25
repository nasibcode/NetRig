import Foundation
import Observation
import OSLog

public enum NetworkEventPhase: String, Sendable, Codable, Hashable {
    case started
    case succeeded
    case failed
    case retried
    case cancelled
    case mocked
    case pinningFailed
}

public enum NetworkLogLevel: Int, Sendable, Comparable {
    case error = 0
    case info = 1
    case debug = 2

    public static func < (lhs: NetworkLogLevel, rhs: NetworkLogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum NetworkAttribute: Sendable, Hashable {
    case string(String)
    case int(Int)
    case bool(Bool)
}

public struct NetworkEvent: Sendable, Identifiable, Equatable {
    public var id: UUID
    public var endpointID: EndpointID
    public var method: HTTPMethod
    public var url: URL?
    public var phase: NetworkEventPhase
    public var statusCode: Int?
    public var duration: Duration
    public var errorCode: String?
    public var attempt: Int
    public var attributes: [String: NetworkAttribute]
    public var redactedHeaders: [String: String]
    public var bodyPreview: String?

    public init(
        id: UUID = UUID(),
        endpointID: EndpointID,
        method: HTTPMethod,
        url: URL?,
        phase: NetworkEventPhase,
        statusCode: Int? = nil,
        duration: Duration = .zero,
        errorCode: String? = nil,
        attempt: Int = 1,
        attributes: [String: NetworkAttribute] = [:],
        redactedHeaders: [String: String] = [:],
        bodyPreview: String? = nil
    ) {
        self.id = id
        self.endpointID = endpointID
        self.method = method
        self.url = url
        self.phase = phase
        self.statusCode = statusCode
        self.duration = duration
        self.errorCode = errorCode
        self.attempt = attempt
        self.attributes = attributes
        self.redactedHeaders = redactedHeaders
        self.bodyPreview = bodyPreview
    }
}

public protocol NetworkObserver: Sendable {
    func observe(_ event: NetworkEvent) async
}

public struct CompositeObserver: NetworkObserver {
    private let observers: [any NetworkObserver]

    public init(_ observers: [any NetworkObserver]) {
        self.observers = observers
    }

    public func observe(_ event: NetworkEvent) async {
        for observer in observers {
            await observer.observe(event)
        }
    }
}

public struct OSLogObserver: NetworkObserver {
    private let logger: Logger
    public var level: NetworkLogLevel

    public init(subsystem: String = "NetRig", category: String = "Network", level: NetworkLogLevel = .info) {
        self.logger = Logger(subsystem: subsystem, category: category)
        self.level = level
    }

    public func observe(_ event: NetworkEvent) async {
        let message = "\(event.phase.rawValue) \(event.method.rawValue) \(event.endpointID) status=\(event.statusCode.map(String.init) ?? "-") attempt=\(event.attempt)"
        switch event.phase {
        case .failed, .pinningFailed, .cancelled:
            logger.error("\(message, privacy: .public)")
        case .retried:
            logger.warning("\(message, privacy: .public)")
        default:
            if level >= .info {
                logger.info("\(message, privacy: .public)")
            }
        }
        if level >= .debug, let preview = event.bodyPreview {
            logger.debug("body=\(preview, privacy: .private)")
        }
    }
}

@MainActor
@Observable
public final class InMemoryEventLog: NetworkObserver {
    public private(set) var events: [NetworkEvent] = []
    public var limit: Int

    public init(limit: Int = 200) {
        self.limit = limit
    }

    nonisolated public func observe(_ event: NetworkEvent) async {
        await append(event)
    }

    public func append(_ event: NetworkEvent) {
        events.insert(event, at: 0)
        if events.count > limit {
            events = Array(events.prefix(limit))
        }
    }

    public func clear() {
        events = []
    }

    public func filtered(phase: NetworkEventPhase?, endpoint: EndpointID?) -> [NetworkEvent] {
        events.filter { event in
            if let phase, event.phase != phase { return false }
            if let endpoint, event.endpointID != endpoint { return false }
            return true
        }
    }

    public func jsonDump() throws -> String {
        let payload = events.map { event -> [String: String] in
            [
                "phase": event.phase.rawValue,
                "id": event.endpointID.rawValue,
                "method": event.method.rawValue,
                "status": event.statusCode.map(String.init) ?? "",
                "error": event.errorCode ?? "",
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

public struct HeaderRedactor: Sendable {
    public var sensitiveKeys: Set<String>
    public var includeBodies: Bool

    public static let `default` = HeaderRedactor()

    public init(
        sensitiveKeys: Set<String> = ["authorization", "cookie", "set-cookie", "x-api-key"],
        includeBodies: Bool = false
    ) {
        self.sensitiveKeys = Set(sensitiveKeys.map { $0.lowercased() })
        self.includeBodies = includeBodies
    }

    public func redact(_ headers: [AnyHashable: Any]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in headers {
            let name = String(describing: key)
            if sensitiveKeys.contains(name.lowercased()) {
                result[name] = "<redacted>"
            } else {
                result[name] = String(describing: value)
            }
        }
        return result
    }

    public func preview(data: Data, level: NetworkLogLevel) -> String? {
        guard includeBodies, level >= .debug else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        if text.count <= 2_000 { return text }
        return String(text.prefix(2_000)) + "…"
    }
}
