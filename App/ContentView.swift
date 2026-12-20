import SwiftUI
import WebKit
import UniformTypeIdentifiers

struct ContentView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "filefly")
        let web = WKWebView(frame: .zero, configuration: config)
        let page = Bundle(for: Coordinator.self).url(forResource: "index", withExtension: "html")!
        web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler, UIDocumentPickerDelegate {
        private var client: FileRunClient?
        private var entries: [FileRunEntry] = []
        private var deleting = false
        private var busy = false
        private let home = "/ROOT/HOME"
        private var selection: CheckedContinuation<URL?, Never>?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let web = message.webView,
                  web.url == Bundle(for: Coordinator.self).url(forResource: "index", withExtension: "html"),
                  let window = web.window, let presenter = window.rootViewController,
                  let body = message.body as? [String: Any], let action = body["action"] as? String,
                  !busy else { return }
            busy = true
            Task {
                defer { busy = false }
                let status: String
                do {
                    status = try await perform(action, index: body["index"] as? Int ?? -1,
                                               window: window, presenter: presenter)
                } catch FileRunError.http(401) {
                    reset()
                    status = "Authorization failed. Sign in again."
                } catch FileRunError.http(let code) {
                    status = "FileRun returned HTTP \(code). Check your server and permissions."
                } catch FileRunError.invalidConfiguration {
                    status = "Check the HTTPS base URL and OAuth client ID."
                } catch {
                    status = error is FileRunError ? "FileRun could not complete the request." : error.localizedDescription
                }
                let rows: [[String: Any]] = entries.map { ["name": $0.filename, "folder": $0.isDirectory] }
                web.callAsyncJavaScript("render(statusText, connected, rows, deleting)",
                    arguments: ["statusText": status, "connected": client != nil,
                                "rows": rows, "deleting": deleting], in: nil, in: .page, completionHandler: nil)
            }
        }

        private func reset() {
            client = nil
            entries = []
            deleting = false
        }

        private func perform(_ action: String, index: Int, window: UIWindow,
                             presenter: UIViewController) async throws -> String {
            if action == "disconnect" {
                reset()
                return "Disconnected."
            }
            if client == nil {
                guard let auth = try await loginOptions(presenter) else { return "Sign-in cancelled." }
                client = try await auth.signIn(window: window)
            }
            guard let client else { throw FileRunError.authorizationFailed }
            switch action {
            case "list", "delete":
                entries = try await client.listFiles(path: home)
                deleting = action == "delete"
                if deleting {
                    return entries.contains { !$0.isDirectory } ? "Choose a file to move to Trash." : "No files to delete."
                }
                return entries.isEmpty ? "Home is empty." : "Home"
            case "upload":
                guard let file = await pickFile(presenter) else { return "Upload cancelled." }
                defer { try? FileManager.default.removeItem(at: file) }
                try await client.uploadFile(file, to: home)
                entries = []
                deleting = false
                return "Uploaded \(file.lastPathComponent). Tap List files to refresh."
            case "trash":
                guard deleting, entries.indices.contains(index), !entries[index].isDirectory else {
                    throw FileRunError.invalidConfiguration
                }
                let name = entries[index].filename
                guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\") else {
                    throw FileRunError.invalidResponse
                }
                guard await confirm(name, presenter) else { return "Deletion cancelled." }
                try await client.moveToTrash(remotePath: home + "/" + name)
                entries.remove(at: index)
                deleting = false
                return "Moved \(name) to Trash."
            default: throw FileRunError.invalidConfiguration
            }
        }

        private func loginOptions(_ presenter: UIViewController) async throws -> FileRunAuth? {
            let env = ProcessInfo.processInfo.environment
            let callback = URL(string: "com.filefly.ios://oauth/callback")!
            let redirectURI = URL(string: "https://192.168.1.11:8443/filefly/oauth/callback")!
            let alert = UIAlertController(title: "Connect to FileRun", message: "Enter your HTTPS base URL and OAuth client ID.", preferredStyle: .alert)
            alert.addTextField {
                $0.placeholder = "https://server.example"
                $0.keyboardType = .URL
                $0.autocapitalizationType = .none
                $0.text = env["FILERUN_BASE_URL"]
            }
            alert.addTextField {
                $0.placeholder = "Client ID"
                $0.autocapitalizationType = .none
                $0.autocorrectionType = .no
                $0.text = env["FILERUN_CLIENT_ID"]
            }
            guard await accept(alert, title: "Sign in", style: .default, presenter: presenter) else { return nil }
            guard let fields = alert.textFields, let url = URL(string: fields[0].text ?? "") else {
                throw FileRunError.invalidConfiguration
            }
            return try FileRunAuth(server: url, clientID: fields[1].text ?? "", callback: callback, redirectURI: redirectURI, scope: "list upload delete")
        }

        private func confirm(_ name: String, _ presenter: UIViewController) async -> Bool {
            let alert = UIAlertController(title: "Move to Trash?", message: name, preferredStyle: .alert)
            return await accept(alert, title: "Move to Trash", style: .destructive, presenter: presenter)
        }

        private func accept(_ alert: UIAlertController, title: String, style: UIAlertAction.Style,
                            presenter: UIViewController) async -> Bool {
            await withCheckedContinuation { result in
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in result.resume(returning: false) })
                alert.addAction(UIAlertAction(title: title, style: style) { _ in result.resume(returning: true) })
                presenter.present(alert, animated: true)
            }
        }

        private func pickFile(_ presenter: UIViewController) async -> URL? {
            await withCheckedContinuation { result in
                selection = result
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
                picker.delegate = self
                presenter.present(picker, animated: true)
            }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            selection?.resume(returning: urls.first)
            selection = nil
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            selection?.resume(returning: nil)
            selection = nil
        }
    }
}
