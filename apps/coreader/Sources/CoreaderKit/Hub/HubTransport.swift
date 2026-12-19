import Foundation

/// One HTTP call to Mastisk. The path is already percent-encoded (use `segment(_:)` for ids)
/// and the body is already JSON, so a request is plain data that tests can compare.
public struct HubRequest: Sendable, Equatable {
    public enum Method: String, Sendable { case get = "GET", post = "POST", put = "PUT", patch = "PATCH", delete = "DELETE" }

    public var method: Method
    public var path: String
    public var query: [String: String]
    public var body: Data?
    public var headers: [String: String]
    public var timeout: TimeInterval

    public init(_ method: Method, _ path: String, query: [String: String] = [:], body: Data? = nil,
                headers: [String: String] = [:], timeout: TimeInterval = 15) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.headers = headers
        self.timeout = timeout
    }

    public static let idempotencyHeader = "Idempotency-Key"
    public var idempotencyKey: String? { headers[Self.idempotencyHeader] }

    /// A path segment with everything but unreserved characters escaped, so an id can never
    /// add a `/` or `?` to the path.
    public static func segment(_ text: String) -> String { escape(text) }

    /// Query values are escaped by hand: `URLComponents.queryItems` leaves `+` alone, and
    /// Mastisk would read the `+` in a search for "c++" as a space.
    public func url(relativeTo base: URL) -> URL? {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        var prefix = parts.percentEncodedPath
        while prefix.hasSuffix("/") { prefix.removeLast() }
        parts.percentEncodedPath = prefix + path
        parts.percentEncodedQuery = query.isEmpty ? nil
            : query.sorted { $0.key < $1.key }.map { "\(Self.escape($0.key))=\(Self.escape($0.value))" }.joined(separator: "&")
        return parts.url
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static func escape(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
}

public struct HubResponse: Sendable, Equatable {
    public var status: Int
    public var body: Data
    /// Response headers, names lower-cased. Empty when the transport does not report them.
    public var headers: [String: String]

    public init(status: Int, body: Data = Data(), headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = headers
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    public var isSuccess: Bool { (200..<300).contains(status) }
}

/// Why a call failed, split by what the caller should do next.
public enum HubError: Error, Sendable, Equatable, CustomStringConvertible {
    /// No answer at all (no connection, DNS, timeout): nothing is known about the server,
    /// so keep the work and try again later.
    case unreachable(String)
    /// The server answered with a non-2xx status. 5xx is the server's trouble; 4xx means
    /// this request itself is wrong and resending it will not help.
    case http(status: Int, message: String)
    /// The server answered 2xx, but not with the shape this call needs.
    case badResponse(String)

    public var isUnreachable: Bool { if case .unreachable = self { true } else { false } }

    public var description: String {
        switch self {
        case .unreachable(let why): "Mastisk is unreachable: \(why)"
        case .http(let status, let message): "Mastisk answered \(status): \(message)"
        case .badResponse(let why): "Unexpected answer from Mastisk: \(why)"
        }
    }
}

/// The only seam to the network: production uses `URLSessionHubTransport`, tests a fake.
/// Implementations return any HTTP status as a `HubResponse` and throw `HubError.unreachable`
/// only when no HTTP answer came back.
public protocol HubTransport: Sendable {
    func send(_ request: HubRequest) async throws -> HubResponse
}

/// Talks to one Mastisk. The session is ephemeral (no cookies, cache or stored credentials)
/// and never follows redirects: a probed host has to answer for itself, not hand the
/// request to some other server.
public final class URLSessionHubTransport: HubTransport {
    private let baseURL: URL
    private let session: URLSession

    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public init(baseURL: URL) {
        self.baseURL = baseURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    public func send(_ request: HubRequest) async throws -> HubResponse {
        guard let url = request.url(relativeTo: baseURL) else { throw HubError.unreachable("invalid address") }
        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = request.body {
            urlRequest.httpBody = body
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else { throw HubError.unreachable("not an HTTP answer") }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields { headers["\(name)".lowercased()] = "\(value)" }
            return HubResponse(status: http.statusCode, body: data, headers: headers)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw HubError.unreachable(error.localizedDescription)
        }
    }
}
