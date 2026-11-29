import Foundation
import VitalsCore

/// No remote configuration, credentials, cookies, disk cache or redirect destinations.
public final class HeatingOilClient: NSObject, URLSessionTaskDelegate {
    public static let endpoint = URL(string: "http://127.0.0.1:8000/api/v1/heating-oil/overview")!

    public func read() async -> HeatingOilReading {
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
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.url == Self.endpoint,
                  http.statusCode == 200, http.mimeType == "application/json",
                  let overview = try? HeatingOilOverview.decode(data) else { return .unavailable }
            return .ready(overview)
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
