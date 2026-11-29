import Foundation
import VitalsCore

/// No remote configuration, credentials, cookies, disk cache or redirect destinations.
public final class HeatingOilClient: NSObject, URLSessionTaskDelegate {
    public static let shared = HeatingOilClient()
    public static let summaryURL = URL(string: "http://127.0.0.1:8000/api/v1/heating-oil/overview?details=false")!
    public static let rejectionsURL = URL(string: "http://127.0.0.1:8000/api/v1/heating-oil/rejections")!

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 4
        config.connectionProxyDictionary = [
            "HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false,
            "ProxyAutoConfigEnable": false, "ProxyAutoDiscoveryEnable": false,
            "ExceptionsList": ["127.0.0.1"]
        ]
        return URLSession(configuration: config)
    }()

    public func summary() async -> HeatingOilReading<HeatingOilOverview> {
        await read(Self.summaryURL, decode: HeatingOilOverview.decode)
    }

    public func rejections() async -> HeatingOilReading<[String: [String?]]> {
        await read(Self.rejectionsURL) { try JSONDecoder().decode([String: [String?]].self, from: $0) }
    }

    private func read<Value: Sendable>(_ url: URL, decode: (Data) throws -> Value) async -> HeatingOilReading<Value> {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await Self.session.data(for: request, delegate: self)
            guard let http = response as? HTTPURLResponse, http.url == url,
                  http.statusCode == 200, http.mimeType == "application/json",
                  let value = try? decode(data) else { return .unavailable }
            return .ready(value)
        } catch {
            return .unreachable
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest,
                           completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
