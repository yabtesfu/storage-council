import Foundation

/// The production transport, and the only file that uses `URLSession`.
///
/// It stores nothing: no cache, no cookies, no credentials. It refuses
/// redirects, so a key sent to one host is never forwarded to another.
public struct URLSessionTransport: HTTPTransport {
    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let maximumResponseBytes = 4_000_000

    public init() {}

    public func send(_ request: HTTPRequest) async throws(TransportFailure) -> HTTPResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        // The per request timeout is an idle timeout; this bounds a reply that trickles in.
        configuration.timeoutIntervalForResource = request.timeout + 60
        let session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        if !request.body.isEmpty { urlRequest.httpBody = request.body }
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }

        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse, data.count <= Self.maximumResponseBytes else { throw TransportFailure.other }
            return HTTPResponse(status: http.statusCode, body: data)
        } catch let failure as TransportFailure {
            throw failure
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                throw .offline
            case .timedOut: throw .timedOut
            case .cancelled: throw .cancelled
            default: throw .other
            }
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .other
        }
    }
}
