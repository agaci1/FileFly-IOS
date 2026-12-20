import Foundation
import AppKit
import CryptoKit
import Network

enum BrowserAuth {

    // Registered FileRun callback
    static let redirectURI = "https://localhost:12345/callback"

    static func signIn(server: URL) async throws -> FileRunClient {

        // STEP 1 - Read application credentials
        let environment = ProcessInfo.processInfo.environment

        guard let clientID = environment["FILERUN_CLIENT_ID"],
              let clientSecret = environment["FILERUN_CLIENT_SECRET"],
              let trustedURL = environment["FILERUN_BASE_URL"],
              !clientID.isEmpty,
              !clientSecret.isEmpty else {

            throw FileRunError.invalidConfiguration
        }

        // STEP 2 - Validate the server
        let base = server.absoluteString
            .replacingOccurrences(
                of: "/+$",
                with: "",
                options: .regularExpression
            )

        let trustedBase = trustedURL
            .replacingOccurrences(
                of: "/+$",
                with: "",
                options: .regularExpression
            )

        guard server.scheme?.lowercased() == "https",
              server.host != nil,
              server.user == nil,
              server.password == nil,
              server.query == nil,
              server.fragment == nil,
              base == trustedBase else {

            throw FileRunError.invalidConfiguration
        }

        // STEP 3 - Generate OAuth state and PKCE verifier
        let state = randomString()
        let verifier = randomString()

        // STEP 4 - Generate SHA-256 challenge
        let hash = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URL(Data(hash))

        // STEP 5 - Construct authorization URL
        let parameters = Network.form([
            ("response_type", "code"),
            ("client_id", clientID),
            ("redirect_uri", redirectURI),
            ("scope", "list upload delete"),
            ("state", state),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256")
        ])

        guard let authorizationURL = URL(
            string: base + "/oauth2/authorize/?" + parameters
        ) else {
            throw FileRunError.invalidConfiguration
        }

        // STEP 6 - Start callback listener and open browser
        print("Opening FileRun login page...")

        let code = try await receiveCode(
            authorizationURL: authorizationURL,
            expectedState: state
        )

        // STEP 7 - Exchange authorization code for token
        guard let tokenURL = URL(
            string: base + "/oauth2/token/"
        ) else {
            throw FileRunError.invalidConfiguration
        }

        let body = Network.form([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("client_id", clientID),
            ("client_secret", clientSecret),
            ("code_verifier", verifier)
        ])

        var request = URLRequest(url: tokenURL)

        request.httpMethod = "POST"
        request.timeoutInterval = 30

        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )

        request.setValue(
            "application/json",
            forHTTPHeaderField: "Accept"
        )

        request.httpBody = Data(body.utf8)

        let response = try await Network.session.data(for: request)

        let data = try Network.checked(response)

        // STEP 8 - Extract access token from JSON
        struct TokenResponse: Decodable {
            let access_token: String
        }

        let result = try JSONDecoder().decode(
            TokenResponse.self,
            from: data
        )

        guard !result.access_token.isEmpty else {
            throw FileRunError.invalidResponse
        }

        // STEP 9 - Return authenticated FileRun client
        return FileRunClient(
            base: server,
            token: result.access_token
        )
    }

    // Generate a secure random URL-safe string
    private static func randomString() -> String {

        let bytes = (0..<32).map { _ in
            UInt8.random(in: 0...255)
        }

        return base64URL(Data(bytes))
    }

    // Convert binary data into URL-safe Base64
    private static func base64URL(_ data: Data) -> String {

        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension BrowserAuth {

    static func receiveCode(
        authorizationURL: URL,
        expectedState: String
    ) async throws -> String {

        let callback = CallbackListener()

        return try await callback.start(
            authorizationURL: authorizationURL,
            expectedState: expectedState
        )
    }
}

// Local HTTP server that receives the browser callback
private final class CallbackListener: @unchecked Sendable {

    private let queue = DispatchQueue(label: "FileFly.Callback")

    private var listener: NWListener?

    private var continuation: CheckedContinuation<String, Error>?

    private var finished = false

    func start(
        authorizationURL: URL,
        expectedState: String
    ) async throws -> String {

        let parameters = NWParameters.tcp

        // Accept connections only from this Mac
        parameters.requiredLocalEndpoint = .hostPort(
            host: "127.0.0.1",
            port: 12345
        )

        let listener = try NWListener(using: parameters)

        self.listener = listener

        return try await withCheckedThrowingContinuation {
            continuation in

            self.continuation = continuation

            listener.stateUpdateHandler = { state in

                switch state {

                case .ready:

                    print("Waiting for authentication...")

                    DispatchQueue.main.async {
                        if !NSWorkspace.shared.open(authorizationURL) {
                            self.queue.async {
                                self.finish(
                                    .failure(FileRunError.authorizationFailed)
                                )
                            }
                        }
                    }

                case .failed(let error):
                    self.finish(.failure(error))

                default:
                    break
                }
            }

            listener.newConnectionHandler = { connection in

                connection.start(queue: self.queue)

                self.receiveRequest(
                    connection,
                    buffer: Data(),
                    expectedState: expectedState
                )
            }

            listener.start(queue: queue)

            // Stop waiting after two minutes
            queue.asyncAfter(deadline: .now() + 120) {

                self.finish(.failure(FileRunError.timedOut))
            }
        }
    }

    private func receiveRequest(
        _ connection: NWConnection,
        buffer: Data,
        expectedState: String
    ) {

        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 8192
        ) { data, _, complete, error in

            guard let data, error == nil else {
                connection.cancel()
                return
            }

            var requestData = buffer
            requestData.append(data)

            guard requestData.count <= 16384 else {
                connection.cancel()
                return
            }

            // Wait until the HTTP headers are complete
            guard requestData.range(
                of: Data("\r\n\r\n".utf8)
            ) != nil else {

                if complete {
                    connection.cancel()
                } else {
                    self.receiveRequest(
                        connection,
                        buffer: requestData,
                        expectedState: expectedState
                    )
                }

                return
            }

            let request = String(
                decoding: requestData,
                as: UTF8.self
            )

            let parts = request
                .components(separatedBy: "\r\n")[0]
                .split(separator: " ")

            guard parts.count == 3,
                  parts[0] == "GET",
                  let components = URLComponents(
                    string: String(parts[1])
                  ),
                  components.path == "/callback" else {

                self.respond(connection, status: 400,
                             message: "Invalid request.")
                return
            }

            let items = components.queryItems ?? []

            // Reject duplicate parameters
            guard Set(items.map(\.name)).count == items.count else {
                self.respond(connection, status: 400,
                             message: "Duplicate parameters.")
                return
            }

            let state = items.first {
                $0.name == "state"
            }?.value

            // Verify OAuth state
            guard state == expectedState else {
                self.respond(connection, status: 400,
                             message: "Invalid state.")
                return
            }

            // Check authorization result
            guard !items.contains(where: { $0.name == "error" }),
                  let code = items.first(
                    where: { $0.name == "code" }
                  )?.value,
                  !code.isEmpty else {

                self.respond(
                    connection,
                    status: 400,
                    message: "Authentication failed."
                ) {
                    self.finish(
                        .failure(FileRunError.authorizationFailed)
                    )
                }

                return
            }

            // Return authorization code to signIn()
            self.respond(
                connection,
                status: 200,
                message: "Authorization received! Return to FileFly."
            ) {
                self.finish(.success(code))
            }
        }
    }

    private func respond(
        _ connection: NWConnection,
        status: Int,
        message: String,
        completion: (@Sendable () -> Void)? = nil
    ) {

        let reason = status == 200 ? "OK" : "Bad Request"

        let response =
            "HTTP/1.1 \(status) \(reason)\r\n" +
            "Content-Type: text/plain; charset=utf-8\r\n" +
            "Content-Length: \(message.utf8.count)\r\n" +
            "Cache-Control: no-store\r\n" +
            "Connection: close\r\n\r\n" +
            message

        connection.send(
            content: Data(response.utf8),
            completion: .contentProcessed { _ in

                connection.cancel()
                completion?()
            }
        )
    }

    // Resume the waiting function exactly once
    private func finish(_ result: Result<String, Error>) {

        guard !finished else {
            return
        }

        finished = true

        listener?.cancel()
        listener = nil

        continuation?.resume(with: result)
        continuation = nil
    }
}
