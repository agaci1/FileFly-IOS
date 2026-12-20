import XCTest
@testable import FileFlyCore

final class FileRunTests: XCTestCase {
    let server = URL(string: "https://example.org/files")!
    let callback = URL(string: "com.example.filefly://oauth/callback")!

    func testPKCE() {
        // RFC 7636 Appendix B gives a known verifier and expected challenge.
        XCTAssertEqual(FileRunAuth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(FileRunAuth.randomValue().count, 43)
    }

    func testLoginURL() throws {
        let auth = try FileRunAuth(server: server, clientID: "a+b", callback: callback)
        let url = try auth.authorizationURL(state: "state", verifier: "private-verifier")
        XCTAssertTrue(url.absoluteString.hasPrefix("https://example.org/files/oauth2/authorize/?"))
        XCTAssertTrue(url.absoluteString.contains("client_id=a%2Bb"))
        XCTAssertFalse(url.absoluteString.contains("private-verifier"))
        XCTAssertThrowsError(try FileRunAuth(server: URL(string: "http://example.org")!, clientID: "x", callback: callback))
    }

    func testCallback() throws {
        let auth = try FileRunAuth(server: server, clientID: "test", callback: callback)
        func read(_ suffix: String) throws -> String {
            try auth.code(from: URL(string: callback.absoluteString + suffix)!, state: "abc")
        }
        XCTAssertEqual(try read("?state=abc&code=a%2Bb%26c"), "a+b&c")
        for bad in ["?state=bad&code=x", "?state=abc&error=denied", "?state=abc",
                    "?state=abc&code=x&code=y", "/other?state=abc&code=x"] {
            XCTAssertThrowsError(try read(bad))
        }
    }

    func testListFiles() throws {
        // A local sample exercises the listing without credentials or a server.
        let json = #"{"success":true,"data":{"files":[{"filename":"Docs","is_dir":1},{"filename":"a.txt","is_dir":"0"}]}}"#
        let files = try FileRunClient.entries(Data(json.utf8))
        let names = files.map { $0.filename + ($0.isDirectory ? "/" : "") }
        XCTAssertEqual(names, ["Docs/", "a.txt"])
        print(names.joined(separator: "\n"))
    }
}
