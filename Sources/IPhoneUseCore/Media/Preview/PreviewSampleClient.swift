import Foundation

final class PreviewSampleClient {
    let generation: String
    private let url: URL
    private let mime: String
    private let session: URLSession

    init(status: [String: Any], resource: String, mime: String) throws {
        guard status["state"] as? String == "streaming", status["mediaHealthy"] as? Bool == true,
            let generation = status["generation"] as? String, let raw = status["url"] as? String,
            var address = URLComponents(string: raw), address.scheme == "http", address.host == "127.0.0.1",
            address.path.hasPrefix("/v/"), address.path.hasSuffix("/"), address.port != nil
        else { throw IPhoneUseError("preview_unavailable", "Start the device preview and wait for a usable frame") }
        address.path += resource
        address.queryItems = [URLQueryItem(name: "generation", value: generation)]
        guard let url = address.url else { throw Self.unavailable }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
        self.session = session
        self.generation = generation
        self.url = url
        self.mime = mime
    }

    deinit { session.invalidateAndCancel() }

    static var unavailable: IPhoneUseError {
        IPhoneUseError("preview_unavailable", "Preview frame unavailable or its display binding changed")
    }

    private final class LocalOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private final class Reply: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        var body: (Data, HTTPURLResponse)?
        var failure: PreviewInputFailure?
    }

    func fetch(budget: TimeInterval, pin: UUID? = nil, verifyingInput: Bool = false,
               query: [URLQueryItem] = []) throws -> (Data, HTTPURLResponse) {
        var address = URLComponents(url: url, resolvingAgainstBaseURL: false)
        address?.queryItems?.append(contentsOf: query)
        if let pin { address?.queryItems?.append(URLQueryItem(name: "id", value: pin.uuidString)) }
        guard let url = address?.url else { throw Self.unavailable }
        let input = url.lastPathComponent == "input-frame" || verifyingInput
        let box = Reply()
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: budget)
        let task = session.dataTask(with: request) { data, response, error in
            if error == nil, let data, let response = response as? HTTPURLResponse,
                response.url == url, response.statusCode == 200, response.mimeType == self.mime,
                response.value(forHTTPHeaderField: "X-Preview-Generation") == self.generation,
                pin == nil || response.value(forHTTPHeaderField: "X-Preview-Pin") == pin?.uuidString,
                data.count <= 4 * 1024 * 1024 {
                box.body = (data, response)
            } else if input {
                if let error {
                    box.failure = (error as? URLError)?.code == .timedOut ? .timeout : .unavailable
                } else if let response = response as? HTTPURLResponse, response.url == url {
                    box.failure = .rejection(response, generation: self.generation)
                }
            }
            box.ready.signal()
        }
        task.resume()
        guard box.ready.wait(timeout: .now() + budget) == .success else {
            task.cancel()
            throw input ? PreviewInputFailure.timeout.error : Self.unavailable
        }
        guard let body = box.body else { throw box.failure?.error ?? Self.unavailable }
        return body
    }

}
