import Foundation

/// 脚本发起的 HTTP 请求。字段都是值类型，方便从 JS 队列递到网络层。
struct LXScriptHTTPRequest: Sendable, Equatable {
    var url: URL
    var method: String
    var headers: [String: String]
    var body: Data?
    var timeout: TimeInterval
}

struct LXScriptHTTPResponse: Sendable, Equatable {
    var statusCode: Int
    var headers: [String: String]
    var body: Data
    var finalURL: URL?
}

enum LXScriptHTTPError: Error, Equatable {
    case invalidURL(String)
    case unsupportedScheme(String)
    case blockedHost(String)
    case responseTooLarge(Int)
    case httpStatus(Int)
    case transport(String)
}

/// `lx.request` 的运行边界：只放行 http(s)，限制响应体大小与超时。
struct LXScriptHTTPPolicy: Sendable {
    var maximumResponseBytes: Int = 20 * 1024 * 1024
    var allowsLocalNetworkHost: Bool = false
    var defaultTimeout: TimeInterval = 10
    var maximumTimeout: TimeInterval = 30

    func validatedURL(_ value: String) throws -> URL {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), let host = url.host else {
            throw LXScriptHTTPError.invalidURL(value)
        }
        guard scheme == "http" || scheme == "https" else {
            throw LXScriptHTTPError.unsupportedScheme(scheme)
        }
        if !allowsLocalNetworkHost, Self.isPrivateHost(host) {
            throw LXScriptHTTPError.blockedHost(host)
        }
        return url
    }

    func clampedTimeout(_ timeout: TimeInterval?) -> TimeInterval {
        let candidate = timeout ?? defaultTimeout
        guard candidate > 0 else { return defaultTimeout }
        return min(candidate, maximumTimeout)
    }

    static func isPrivateHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower.hasSuffix(".local") { return true }
        let parts = lower.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (0, _): return true
        case (192, 168): return true
        case (172, 16...31): return true
        case (169, 254): return true
        default: return false
        }
    }
}

protocol LXScriptHTTPClient: Sendable {
    func send(_ request: LXScriptHTTPRequest) async throws -> LXScriptHTTPResponse
}

/// 默认实现：一个不带 Cookie 的临时会话，按 `LXScriptHTTPPolicy` 校验 URL。
struct LXScriptURLSessionClient: LXScriptHTTPClient {
    let policy: LXScriptHTTPPolicy
    private let session: URLSession

    init(policy: LXScriptHTTPPolicy) {
        self.policy = policy
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = policy.maximumTimeout
        configuration.timeoutIntervalForResource = policy.maximumTimeout
        configuration.httpMaximumConnectionsPerHost = 4
        self.session = URLSession(configuration: configuration)
    }

    func send(_ request: LXScriptHTTPRequest) async throws -> LXScriptHTTPResponse {
        var urlRequest = URLRequest(url: try policy.validatedURL(request.url.absoluteString))
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = policy.clampedTimeout(request.timeout)
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        urlRequest.httpBody = request.body
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw LXScriptHTTPError.transport("不是 HTTP 响应")
            }
            guard data.count <= policy.maximumResponseBytes else {
                throw LXScriptHTTPError.responseTooLarge(data.count)
            }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                guard let key = key as? String, let value = value as? String else { continue }
                headers[key] = value
            }
            return LXScriptHTTPResponse(
                statusCode: http.statusCode,
                headers: headers,
                body: data,
                finalURL: http.url
            )
        } catch let error as LXScriptHTTPError {
            throw error
        } catch {
            throw LXScriptHTTPError.transport(error.localizedDescription)
        }
    }
}

/// 把 JS 侧传来的 options 解析成 `LXScriptHTTPRequest`。
enum LXScriptHTTPOptionParser {
    static func request(
        fromOptionsJSON json: String,
        policy: LXScriptHTTPPolicy
    ) throws -> LXScriptHTTPRequest {
        guard let data = json.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlText = payload["url"] as? String else {
            throw LXScriptHTTPError.invalidURL(json)
        }
        let object = payload["options"] as? [String: Any] ?? [:]
        let url = try policy.validatedURL(urlText)
        let method = (object["method"] as? String)?.uppercased() ?? "GET"
        var headers: [String: String] = [:]
        if let rawHeaders = object["headers"] as? [String: Any] {
            for (key, value) in rawHeaders {
                headers[key] = stringValue(value)
            }
        }
        var body = bodyData(from: object)
        if let form = object["form"] as? [String: Any] {
            var components = URLComponents()
            components.queryItems = form.map { URLQueryItem(name: $0.key, value: stringValue($0.value)) }
            if let encoded = components.percentEncodedQuery {
                body = encoded.data(using: .utf8)
                if headers["Content-Type"] == nil {
                    headers["Content-Type"] = "application/x-www-form-urlencoded"
                }
            }
        }
        let timeout = (object["timeout"] as? NSNumber)?.doubleValue
        return LXScriptHTTPRequest(
            url: url,
            method: method,
            headers: headers,
            body: body,
            timeout: policy.clampedTimeout(timeout)
        )
    }

    static func bodyData(from object: [String: Any]) -> Data? {
        switch object["body"] {
        case let text as String:
            return text.data(using: .utf8)
        case let dictionary as [String: Any]:
            if let bytes = dictionary["__lxBytes"] as? [NSNumber] {
                return Data(bytes.map { UInt8(truncating: $0) })
            }
            if let json = try? JSONSerialization.data(withJSONObject: dictionary) {
                return json
            }
            return nil
        default:
            return nil
        }
    }

    static func stringValue(_ value: Any) -> String {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        default: return String(describing: value)
        }
    }
}
