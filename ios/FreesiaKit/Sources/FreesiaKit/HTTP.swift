import Foundation

public struct ApiError: Error, Equatable, LocalizedError, Sendable {
    public enum Kind: String, Sendable { case auth, busy, audio, server, network, timeout, config }

    public let kind: Kind
    public let message: String
    public let httpStatus: Int

    public init(_ kind: Kind, _ message: String, httpStatus: Int = 0) {
        self.kind = kind; self.message = message; self.httpStatus = httpStatus
    }

    public var errorDescription: String? { message }
}

public struct HTTPResult: Sendable {
    public let status: Int
    public let data: Data
    /// Header names in lower case.
    public let headers: [String: String]

    public init(status: Int, data: Data, headers: [String: String] = [:]) {
        self.status = status; self.data = data; self.headers = headers
    }

    public var ok: Bool { (200..<300).contains(status) }

    /// The body as a JSON object; anything else reads as an empty object.
    public var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

public enum TransportFailure: Error, Sendable { case timeout, network }

/// One HTTP exchange. `timeout` is how long the server may stay silent.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest, body: Data?, timeout: TimeInterval) async throws -> HTTPResult
}

/// URLSession without cookies, caches or redirects: API keys travel in headers
/// and must never follow a redirect to another host.
public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!

    public override init() {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.timeoutIntervalForResource = 20 * 60
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    public func send(_ request: URLRequest, body: Data?, timeout: TimeInterval) async throws -> HTTPResult {
        var req = request
        req.timeoutInterval = timeout
        do {
            let (data, response): (Data, URLResponse)
            if let body {
                (data, response) = try await session.upload(for: req, from: body)
            } else {
                (data, response) = try await session.data(for: req)
            }
            guard let http = response as? HTTPURLResponse else { throw TransportFailure.network }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let k = key as? String, let v = value as? String { headers[k.lowercased()] = v }
            }
            return HTTPResult(status: http.statusCode, data: data, headers: headers)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw error.code == .timedOut ? TransportFailure.timeout : TransportFailure.network
        }
    }
}

/// multipart/form-data body, built in memory (a dictation is a few megabytes at most).
struct MultipartForm {
    let boundary = "FreesiaFormBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
    private var body = Data()

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    private static func quoted(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    mutating func field(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(name))\"\r\n\r\n".utf8))
        body.append(Data(value.utf8))
        body.append(Data("\r\n".utf8))
    }

    mutating func file(_ name: String, filename: String, mime: String, data: Data) {
        body.append(Data(("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(name))\"; filename=\"\(Self.quoted(filename))\"\r\n" +
            "Content-Type: \(mime)\r\n\r\n").utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    func finished() -> Data {
        var out = body
        out.append(Data("--\(boundary)--\r\n".utf8))
        return out
    }
}

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String { self[key] as? String ?? "" }
    func object(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func array(_ key: String) -> [Any] { self[key] as? [Any] ?? [] }
    func double(_ key: String) -> Double { (self[key] as? NSNumber)?.doubleValue ?? 0 }
    func int(_ key: String) -> Int { (self[key] as? NSNumber)?.intValue ?? 0 }
    func bool(_ key: String, default fallback: Bool = false) -> Bool { (self[key] as? Bool) ?? fallback }
}
