import Foundation
import Security

// MARK: - SSL Certificate Trust (pure iOS platform delegate for non-Cay URLSession / WKWebView)

nonisolated func handleTrustAllServerTrustChallenge(
    _ challenge: URLAuthenticationChallenge
) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
          let serverTrust = challenge.protectionSpace.serverTrust else {
        return (.performDefaultHandling, nil)
    }
    SecTrustSetPolicies(serverTrust, SecPolicyCreateBasicX509())
    _ = SecTrustEvaluateWithError(serverTrust, nil)
    if let exceptions = SecTrustCopyExceptions(serverTrust) {
        SecTrustSetExceptions(serverTrust, exceptions)
    }
    return (.useCredential, URLCredential(trust: serverTrust))
}

nonisolated final class TrustAllCertsDelegate: NSObject {
    static let shared = TrustAllCertsDelegate()
}

extension TrustAllCertsDelegate: URLSessionDelegate, URLSessionTaskDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        handleTrustAllServerTrustChallenge(challenge)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        handleTrustAllServerTrustChallenge(challenge)
    }
}
