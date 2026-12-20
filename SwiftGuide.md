# FileFlyCore for iOS

Open FileFlyCore.xcodeproj, select FileFlyChecks and an iPhone simulator, then press Command-U. The project keeps its existing iOS 27.2 deployment target. No server or credentials are needed for the unit tests. The names Docs/ and a.txt come from a sample response.

## From Java to Swift

1. Start in FileRunTests.swift. testCallback shows how FileFly accepts a code and rejects an unrelated login. testListFiles shows the console output.
2. Read FileRunAuth.swift. The host supplies a trusted HTTPS server URL, a client ID and a registered callback such as com.example.filefly://oauth/callback. Replace the example with a scheme under your control. FileRun must accept that exact callback. The Java localhost callback is separate.
3. An iOS host with an active window calls try await auth.signIn(window: window). The framework has no app entry point or custom screens. The system presents sign-in. The resulting FileRunClient holds the token only in memory.
4. Call try await client.listFiles() for /ROOT/HOME. The client also exposes uploadFile(_:to:) and moveToTrash(remotePath:). The default scope is list. Request additional scopes only after confirming the server permits the desired operations.

## Local authentication

For a Debug simulator host using the existing confidential client, supply FILERUN_BASE_URL, FILERUN_CLIENT_ID and FILERUN_CLIENT_SECRET in the local launch environment. The first two must exactly match the trusted registration passed to FileRunAuth, including any trailing slash. Keep secrets out of shared schemes and source control. The simulator must trust the HTTPS certificate.

Device and release builds send no client secret. They require a FileRun registration supporting public PKCE clients or a separate server-side exchange implementation. The current secret-required registration cannot be used as-is on a device. Confirm callback support before building a host. No live requests are made by the test suite.
