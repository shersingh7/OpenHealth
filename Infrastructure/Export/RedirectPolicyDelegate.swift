import Foundation

/// Keeps every upload, including unauthenticated health payloads, on its HTTPS origin.
/// Never logs headers, bodies, or full URLs.
final class RedirectPolicyDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let allowed = RedirectOriginPolicy.shouldAllowRedirect(
            originalURL: task.originalRequest?.url,
            redirectURL: request.url
        )
        if !allowed {
            AppLogger.export.error("Rejected unsafe redirect (scheme/origin policy)")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
