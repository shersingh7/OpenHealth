import Foundation

/// Pure redirect policy for REST uploads. Never logs URLs.
public enum RedirectOriginPolicy {

    /// A redirect must not take the payload outside the configured HTTPS origin,
    /// even when no authentication headers are present.
    public static func shouldAllowRedirect(originalURL: URL?, redirectURL: URL?) -> Bool {
        guard let originalURL, let redirectURL,
              originalURL.scheme?.lowercased() == "https",
              redirectURL.scheme?.lowercased() == "https",
              redirectURL.user == nil, redirectURL.password == nil,
              let host = originalURL.host?.lowercased(), !host.isEmpty,
              host == redirectURL.host?.lowercased() else {
            return false
        }
        return (originalURL.port ?? 443) == (redirectURL.port ?? 443)
    }
}
