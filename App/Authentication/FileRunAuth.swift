import Foundation             // URLs, JSON and networking
import CryptoKit              // SHA-256 for PKCE
import AuthenticationServices // iOS handles the browser and callback
import UIKit                  // The host app supplies a window for sign-in

public struct FileRunAuth {
    let base: URL
    let clientID: String
    let callback: URL
    let redirectURI: URL
    let scope: String

    // Step 1. Use a trusted registration supplied by the app, never a secret
    // paired with an arbitrary user-entered address.
    public init(server: URL, clientID: String, callback: URL, redirectURI: URL, scope: String = "list") throws {
        guard server.scheme?.lowercased() == "https", server.host != nil,
              server.user == nil, server.password == nil, server.query == nil, server.fragment == nil,
              let scheme = callback.scheme, scheme.contains("."), callback.host != nil,
              callback.user == nil, callback.password == nil, callback.port == nil,
              callback.query == nil, callback.fragment == nil, !clientID.isEmpty else {
            throw FileRunError.invalidConfiguration
        }
        self.base = server
        self.clientID = clientID
        self.callback = callback
        self.redirectURI = redirectURI
        self.scope = scope
    }

    // Step 2. Generate separate random values for state and the private verifier.
    static func encoded(_ bytes: Data) -> String {
        bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func randomValue() -> String {
        encoded(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    // Step 3. Send the hash now and prove possession of the verifier later.
    static func challenge(_ verifier: String) -> String {
        encoded(
            Data(
                SHA256.hash(
                    data: Data(verifier.utf8)
                )
            )
        )
    }

    func authorizationURL(state: String, verifier: String) throws -> URL {
        var parts = URLComponents(
            url: base.appendingPathComponent("oauth2/authorize", isDirectory: true),
            resolvingAgainstBaseURL: false
        )
        parts?.percentEncodedQuery = Network.form([
            ("response_type", "code"),
            ("client_id", clientID),
            ("redirect_uri", redirectURI.absoluteString),
            ("scope", scope),
            ("state", state),
            ("code_challenge", Self.challenge(verifier)),
            ("code_challenge_method", "S256")
        ])
        guard let
                rl = parts?.url
        else {
            throw FileRunError.invalidConfiguration
        }
        return url
    }

    // Step 4. Check the exact destination before trusting the returned code.
    func code(from url: URL, state: String) throws -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw FileRunError.invalidCallback
        }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        let fields = parts.queryItems ?? []
        parts.query = nil
        guard parts.url == callback, Set(fields.map(\.name)).count == fields.count,
              fields.first(where: { $0.name == "state" })?.value == state else {
            throw FileRunError.invalidCallback
        }
        guard !fields.contains(where: { $0.name == "error" }),
              let code = fields.first(where: { $0.name == "code" })?.value,
              !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FileRunError.authorizationFailed
        }
        return code
    }

    // Step 5. The app calls this once. Await suspends the task while iOS
    // shows the sign-in page. No localhost server or console input is needed.
    @MainActor public func signIn(window: UIWindow) async throws -> FileRunClient {
        let state = Self.randomValue()
        let verifier = Self.randomValue()
        let page = try authorizationURL(state: state, verifier: verifier)
        let browser = LoginBrowser(window: window)
        let result = try await browser.open(page, scheme: callback.scheme!)
        let authorizationCode = try code(from: result, state: state)

        // Step 6. Exchange the short-lived code directly with the registered server.
        var fields = [("grant_type", "authorization_code"), ("client_id", clientID),
                      ("redirect_uri", redirectURI.absoluteString), ("code", authorizationCode),
                      ("code_verifier", verifier)]
        #if DEBUG && targetEnvironment(simulator)
        // Local testing only. Never put a client secret in the shipped app.
        let env = ProcessInfo.processInfo.environment
        if let secret = env["FILERUN_CLIENT_SECRET"], !secret.isEmpty {
            guard env["FILERUN_BASE_URL"] == base.absoluteString,
                  env["FILERUN_CLIENT_ID"] == clientID else { throw FileRunError.invalidConfiguration }
            fields.append(("client_secret", secret))
        }
        #endif
        var request = URLRequest(
            url: base.appendingPathComponent("oauth2/token", isDirectory: true)
        )
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Network.form(fields).utf8)

        // Step 7. Return an authenticated client. Keep the token in memory.
        struct Token: Decodable { let access_token: String }
        let data = try Network.checked(await Network.session.data(for: request))
        let token = try JSONDecoder().decode(Token.self, from: data).access_token
        guard !token.isEmpty, !token.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            throw FileRunError.invalidResponse
        }
        return FileRunClient(base: base, token: token)
    }
}

// Like Java's CompletableFuture, a continuation delivers one result to the waiter.
@MainActor private final class LoginBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    let window: UIWindow
    var session: ASWebAuthenticationSession?
    var waiter: CheckedContinuation<URL, Error>?
    var timeout: Task<Void, Never>?

    init(window: UIWindow) { self.window = window }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    func open(_ url: URL, scheme: String) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter = continuation
                let login = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { url, error in
                    Task { @MainActor in
                        if let url { self.finish(.success(url)) }
                        else { self.finish(.failure(error ?? FileRunError.authorizationFailed)) }
                    }
                }
                session = login
                login.presentationContextProvider = self
                guard login.start() else { finish(.failure(FileRunError.authorizationFailed)); return }
                timeout = Task {
                    do { try await Task.sleep(for: .seconds(120)) } catch { return }
                    finish(.failure(FileRunError.timedOut))
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    // Ignore late callbacks if timeout or cancellation already ended the wait.
    func finish(_ result: Result<URL, Error>) {
        guard let continuation = waiter else { return }
        waiter = nil
        timeout?.cancel()
        timeout = nil
        session?.cancel()
        session = nil
        continuation.resume(with: result)
    }
}
