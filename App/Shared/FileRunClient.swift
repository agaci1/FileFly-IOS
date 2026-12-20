import Foundation // URLSession handles HTTPS. Decodable reads FileRun's JSON.

public enum FileRunError: Error {
    case invalidConfiguration, invalidCallback, authorizationFailed, timedOut
    case http(Int), invalidResponse, operationFailed
}

// Step 1. Keep credentials on the original server, even if it returns a redirect.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum Network {
    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    // Encode each value separately so a filename containing & or + survives.
    static func form(_ fields: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields.map { key, value in
            key + "=" + value.addingPercentEncoding(withAllowedCharacters: allowed)!
        }.joined(separator: "&")
    }

    static func checked(_ result: (Data, URLResponse)) throws -> Data {
        guard let response = result.1 as? HTTPURLResponse else { throw FileRunError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else {
            if let json = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any] {
                print("Error:", json["error"] ?? "Unknown")
                print("Description:", json["error_description"] ?? "No description")
            }

            throw FileRunError.http(response.statusCode)
        }
        return result.0
    }
}

// Step 2. Convert the two fields used by Java's listing loop into Swift properties.
public struct FileRunEntry: Decodable {
    public let filename: String
    public let isDirectory: Bool
    enum Keys: String, CodingKey { case filename, is_dir }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        filename = try values.decode(String.self, forKey: .filename)
        if let flag = try? values.decode(Bool.self, forKey: .is_dir) {
            isDirectory = flag
        } else if let number = try? values.decode(Int.self, forKey: .is_dir) {
            isDirectory = number == 1
        } else {
            isDirectory = try values.decode(String.self, forKey: .is_dir) == "1"
        }
    }
}

// Step 3. This replaces Main's menu actions. A signed-in client owns one token.
public struct FileRunClient {
    let base: URL
    let token: String

    func request(_ action: String, method: String) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent("api.php/Drive/files/" + action))
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    // HTTP success and FileRun's JSON success flag are separate checks.
    private struct Reply: Decodable {
        struct Listing: Decodable { let files: [FileRunEntry] }
        let success: Bool
        let data: Listing?
    }
    private struct Status: Decodable { let success: Bool }

    static func entries(_ data: Data) throws -> [FileRunEntry] {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.success, let files = reply.data?.files else { throw FileRunError.operationFailed }
        return files
    }

    // Step 4. Preserve FileRun's case-sensitive home path.
    public func listFiles(path: String = "/ROOT/HOME") async throws -> [FileRunEntry] {
        var get = request("browse", method: "GET")
        get.url?.append(queryItems: [URLQueryItem(name: "path", value: path)])
        return try Self.entries(Network.checked(await Network.session.data(for: get)))
    }

    // Step 5. Stream a readable local file instead of loading it all into memory.
    public func uploadFile(_ file: URL, to folder: String) async throws {
        var put = request("upload", method: "PUT")
        let query = Network.form([("path", folder), ("filePath", file.lastPathComponent), ("startByte", "0")])
        var parts = URLComponents(url: put.url!, resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = query
        put.url = parts.url
        put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let data = try Network.checked(await Network.session.upload(for: put, fromFile: file))
        guard try JSONDecoder().decode(Status.self, from: data).success else { throw FileRunError.operationFailed }
    }

    // Step 6. Use a full remote path. permanent=0 requests a move to trash.
    public func moveToTrash(remotePath: String) async throws {
        var post = request("delete", method: "POST")
        post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        post.httpBody = Data(Network.form([("path", remotePath), ("permanent", "0")]).utf8)
        let data = try Network.checked(await Network.session.data(for: post))
        guard try JSONDecoder().decode(Status.self, from: data).success else { throw FileRunError.operationFailed }
    }
}
