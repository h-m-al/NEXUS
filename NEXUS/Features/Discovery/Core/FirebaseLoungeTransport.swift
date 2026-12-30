import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct LoungeStreamConnection: Sendable {
    let snapshots: AsyncThrowingStream<LoungeRoster, Error>
    let cancel: @Sendable () -> Void

    static func open(request: URLRequest, uid: String, namespace: String) -> Self {
        let channel = AsyncThrowingStream<LoungeRoster, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let reader = LoungeStreamReader(request: request, uid: uid, namespace: namespace, output: channel.continuation)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 21_600
        // All mutable parser state is confined to this URLSession's serial delegate queue.
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: reader, delegateQueue: queue)
        let task = session.dataTask(with: request)
        let cancel: @Sendable () -> Void = { session.invalidateAndCancel() }
        channel.continuation.onTermination = { _ in cancel() }
        task.resume()
        return Self(snapshots: channel.stream, cancel: cancel)
    }
}

/// A 307 may point to Firebase's internal serving shard. Keep the path, namespace and credential scope intact.
nonisolated enum LoungeStreamRedirect {
    static func trusted(_ destination: URL, original: URLRequest, namespace: String, status: Int) -> URLRequest? {
        guard status == 307, let initial = original.url,
              let source = URLComponents(url: initial, resolvingAgainstBaseURL: false),
              var target = URLComponents(url: destination, resolvingAgainstBaseURL: false),
              let host = target.host, target.user == nil, target.password == nil, target.fragment == nil,
              target.percentEncodedPath == source.percentEncodedPath else { return nil }
        let sameOrigin = target.scheme == source.scheme && host == source.host && target.port == source.port
        let shard = source.scheme == "https" && target.scheme == "https" && target.port == nil &&
            host.range(of: #"^s-[a-z0-9-]+(?:\.[a-z0-9-]+)?\.(?:firebaseio\.com|firebasedatabase\.app)\z"#,
                       options: .regularExpression) != nil
        let namespaces = target.queryItems?.filter { $0.name == "ns" } ?? []
        guard sameOrigin || shard, namespaces.allSatisfy({ $0.value == namespace }),
              sameOrigin || namespaces.count == 1,
              let auth = source.queryItems?.first(where: { $0.name == "auth" })?.value else { return nil }
        target.queryItems = [URLQueryItem(name: "auth", value: auth), URLQueryItem(name: "ns", value: namespace)]
        guard let url = target.url else { return nil }
        var result = original
        result.url = url
        return result
    }
}

nonisolated private final class LoungeStreamReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let original: URLRequest
    private let namespace: String
    private let output: AsyncThrowingStream<LoungeRoster, Error>.Continuation
    private var parser = LoungeEventDecoder()
    private var reducer: LoungeRosterReducer
    private var redirects = 0

    init(request: URLRequest, uid: String, namespace: String, output: AsyncThrowingStream<LoungeRoster, Error>.Continuation) {
        self.original = request
        self.namespace = namespace
        self.output = output
        self.reducer = LoungeRosterReducer(currentUser: uid)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 3, let url = request.url,
              let approved = LoungeStreamRedirect.trusted(url, original: original, namespace: namespace, status: response.statusCode) else {
            output.finish(throwing: LoungeStreamIssue.unsafeRedirect)
            completionHandler(nil)
            return
        }
        completionHandler(approved)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            output.finish(throwing: LoungeStreamIssue.invalidEvent)
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 200 && http.mimeType?.lowercased() == "text/event-stream" {
            completionHandler(.allow)
        } else {
            let error: LoungeStreamIssue
            switch http.statusCode {
            case 401, 403: error = .denied
            case 408, 429, 500...599: error = .disconnected
            default: error = .invalidEvent
            }
            output.finish(throwing: error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try parser.append(data) { frame in
                if let snapshot = try reducer.apply(frame) { output.yield(snapshot) }
            }
        } catch {
            output.finish(throwing: error)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Transport errors may contain a token-bearing URL. Report only a sanitized connection state.
        output.finish(throwing: LoungeStreamIssue.disconnected)
        session.finishTasksAndInvalidate()
    }
}
