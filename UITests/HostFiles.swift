import Foundation
import XCTest

/// Files on the Mac that runs the test sshd, read through `Scripts/uitest-files.py`: a phone has its own `/tmp`.
enum HostFiles {
    static func contents(_ path: String) -> Data? {
        send("GET", "file", path)
    }

    static func text(_ path: String) -> String? {
        contents(path).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func names(in directory: String) -> Set<String> {
        Set(send("GET", "list", directory).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [])
    }

    static func remove(_ path: String) {
        _ = send("DELETE", "file", path)
    }

    private static func send(_ method: String, _ action: String, _ path: String) -> Data? {
        let environment = ProcessInfo.processInfo.environment
        guard let base = environment["PS_TEST_FILES_URL"].flatMap(URL.init(string:)) else {
            XCTFail("PS_TEST_FILES_URL not set")
            return nil
        }
        var request = URLRequest(
            url: base.appending(path: action).appending(queryItems: [URLQueryItem(name: "path", value: path)]),
            cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = method
        request.setValue("Bearer \(environment["PS_TEST_FILES_KEY"] ?? "")", forHTTPHeaderField: "Authorization")
        nonisolated(unsafe) var body: Data?
        nonisolated(unsafe) var status = 0
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            body = data
            done.signal()
        }.resume()
        done.wait()
        if status != 200, status != 404 { XCTFail("no test files from the Mac: \(action) \(path), status \(status)") }
        return status == 200 ? body : nil
    }
}
