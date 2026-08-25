import Foundation

/// How JSON object keys relate to Swift property names on this client.
public enum JSONKeyMapping: Sendable, Hashable {
    /// JSON keys match Swift names as written (`userId` stays `userId`).
    case identity
    /// JSON snake_case (`user_id`) maps to Swift camelCase (`userId`). This is the default.
    case snakeCase
}

/// How `Date` values are written and read on this client.
public enum JSONDateMapping: Sendable, Hashable {
    case iso8601
    case secondsSince1970
    case millisecondsSince1970
    case deferredToDate
}

/// How `Data` values are written and read on this client.
public enum JSONDataMapping: Sendable, Hashable {
    case base64
    case deferredToData
}

public struct RequestEncoder: Sendable {
    public var jsonEncoder: JSONEncoder
    public var jsonDecoder: JSONDecoder

    /// Client-owned JSON coding. Defaults match common REST APIs (ISO-8601 dates, snake_case keys).
    /// For `JSONEncoder.KeyEncodingStrategy.custom` or a formatted date decoder, pass `jsonEncoder` / `jsonDecoder` instead.
    public init(
        keyMapping: JSONKeyMapping = .snakeCase,
        dateMapping: JSONDateMapping = .iso8601,
        dataMapping: JSONDataMapping = .base64,
        outputFormatting: JSONEncoder.OutputFormatting = [.sortedKeys]
    ) {
        self.jsonEncoder = RequestEncoder.makeJSONEncoder(
            keyMapping: keyMapping,
            dateMapping: dateMapping,
            dataMapping: dataMapping,
            outputFormatting: outputFormatting
        )
        self.jsonDecoder = RequestEncoder.makeJSONDecoder(
            keyMapping: keyMapping,
            dateMapping: dateMapping,
            dataMapping: dataMapping
        )
    }

    public init(jsonEncoder: JSONEncoder, jsonDecoder: JSONDecoder) {
        self.jsonEncoder = jsonEncoder
        self.jsonDecoder = jsonDecoder
    }

    public static func makeJSONEncoder(
        keyMapping: JSONKeyMapping = .snakeCase,
        dateMapping: JSONDateMapping = .iso8601,
        dataMapping: JSONDataMapping = .base64,
        outputFormatting: JSONEncoder.OutputFormatting = [.sortedKeys]
    ) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = dateMapping.encodingStrategy
        encoder.keyEncodingStrategy = keyMapping.encodingStrategy
        encoder.dataEncodingStrategy = dataMapping.encodingStrategy
        encoder.outputFormatting = outputFormatting
        return encoder
    }

    public static func makeJSONDecoder(
        keyMapping: JSONKeyMapping = .snakeCase,
        dateMapping: JSONDateMapping = .iso8601,
        dataMapping: JSONDataMapping = .base64
    ) -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = dateMapping.decodingStrategy
        decoder.keyDecodingStrategy = keyMapping.decodingStrategy
        decoder.dataDecodingStrategy = dataMapping.decodingStrategy
        return decoder
    }

    public func encode<E: Endpoint>(_ endpoint: E, baseURL: URL, defaultHeaders: HTTPHeaders, timeout: TimeInterval) throws -> PreparedRequest {
        guard var components = URLComponents(url: baseURL.appending(path: trimmedPath(endpoint.path)), resolvingAgainstBaseURL: false) else {
            throw NetRigError.invalidURL(endpoint.path)
        }
        if !endpoint.query.isEmpty {
            components.queryItems = (components.queryItems ?? []) + endpoint.query
        }
        guard let url = components.url else {
            throw NetRigError.invalidURL(endpoint.path)
        }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.rawValue
        request.timeoutInterval = endpoint.timeout ?? timeout
        if let cachePolicy = endpoint.cachePolicy {
            request.cachePolicy = cachePolicy
        }

        var headers = defaultHeaders
        headers.merge(endpoint.headers)
        headers.applying(to: &request)

        try applyBody(endpoint, to: &request)
        return PreparedRequest(
            urlRequest: request,
            endpointID: endpoint.id,
            method: endpoint.method,
            path: endpoint.path,
            retryPolicy: endpoint.retryPolicy ?? .default,
            excludeInterceptorIDs: endpoint.excludeInterceptorIDs,
            interceptorWhitelist: endpoint.interceptorWhitelist
        )
    }

    private func trimmedPath(_ path: String) -> String {
        if path.hasPrefix("/") { return String(path.dropFirst()) }
        return path
    }

    private func applyBody<E: Endpoint>(_ endpoint: E, to request: inout URLRequest) throws {
        switch endpoint.encoding {
        case .empty:
            request.httpBody = nil
        case .json:
            guard !(endpoint.body is EmptyBody) else {
                request.httpBody = nil
                return
            }
            guard let encodable = endpoint.body as? any Encodable else {
                throw NetRigError.encoding("JSON body must be Encodable")
            }
            request.httpBody = try jsonEncoder.encode(AnyEncodable(encodable))
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        case .urlForm:
            guard let encodable = endpoint.body as? any Encodable else {
                throw NetRigError.encoding("Form body must be Encodable")
            }
            let data = try jsonEncoder.encode(AnyEncodable(encodable))
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NetRigError.encoding("Form body must encode to an object")
            }
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: ":#[]@!$&'()*+,;=")
            let pairs = object.map { key, value -> String in
                let encodedKey = "\(key)".addingPercentEncoding(withAllowedCharacters: allowed) ?? "\(key)"
                let encodedValue = "\(value)".addingPercentEncoding(withAllowedCharacters: allowed) ?? "\(value)"
                return "\(encodedKey)=\(encodedValue)"
            }
            request.httpBody = pairs.joined(separator: "&").data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        case .multipart(let boundary):
            guard let data = endpoint.body as? Data else {
                throw NetRigError.encoding("Multipart body must be Data")
            }
            request.httpBody = data
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            }
        case .raw:
            guard let data = endpoint.body as? Data else {
                throw NetRigError.encoding("Raw body must be Data")
            }
            request.httpBody = data
        }
    }
}

private struct AnyEncodable: Encodable {
    private let encodeClosure: (Encoder) throws -> Void

    init(_ value: any Encodable) {
        encodeClosure = { encoder in
            try value.encode(to: encoder)
        }
    }

    func encode(to encoder: Encoder) throws {
        try encodeClosure(encoder)
    }
}

private extension JSONKeyMapping {
    var encodingStrategy: JSONEncoder.KeyEncodingStrategy {
        switch self {
        case .identity: .useDefaultKeys
        case .snakeCase: .convertToSnakeCase
        }
    }

    var decodingStrategy: JSONDecoder.KeyDecodingStrategy {
        switch self {
        case .identity: .useDefaultKeys
        case .snakeCase: .convertFromSnakeCase
        }
    }
}

private extension JSONDateMapping {
    var encodingStrategy: JSONEncoder.DateEncodingStrategy {
        switch self {
        case .iso8601: .iso8601
        case .secondsSince1970: .secondsSince1970
        case .millisecondsSince1970: .millisecondsSince1970
        case .deferredToDate: .deferredToDate
        }
    }

    var decodingStrategy: JSONDecoder.DateDecodingStrategy {
        switch self {
        case .iso8601: .iso8601
        case .secondsSince1970: .secondsSince1970
        case .millisecondsSince1970: .millisecondsSince1970
        case .deferredToDate: .deferredToDate
        }
    }
}

private extension JSONDataMapping {
    var encodingStrategy: JSONEncoder.DataEncodingStrategy {
        switch self {
        case .base64: .base64
        case .deferredToData: .deferredToData
        }
    }

    var decodingStrategy: JSONDecoder.DataDecodingStrategy {
        switch self {
        case .base64: .base64
        case .deferredToData: .deferredToData
        }
    }
}
