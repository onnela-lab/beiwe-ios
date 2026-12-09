import Foundation
import Network

/// P6 phase C: a small HTTP/1.1 server on 127.0.0.1 (random port) that stands in for the Beiwe backend's survey
/// endpoint. Each request to `/download_surveys/ios/` is answered from a script (delay, status, body); every other
/// path gets a 404. Every request is counted. Nothing leaves the machine: the listener is bound to the loopback address.
final class LocalSurveyServer {
    static let surveyPath = "/download_surveys/ios/"

    struct Reply {
        var status = 200
        var body = Data()
        var delay: TimeInterval = 0

        static func json(_ text: String, status: Int = 200, delay: TimeInterval = 0) -> Reply {
            Reply(status: status, body: Data(text.utf8), delay: delay)
        }
    }

    struct Seen {
        let path: String
        let body: String
    }

    private let queue = DispatchQueue(label: "p6.local-survey-server")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var script: (Int) -> Reply = { _ in Reply() }
    private var seen: [Seen] = []
    private var surveyRequests = 0
    private var replied = 0
    private(set) var port: UInt16 = 0

    var url: String { "http://127.0.0.1:\(port)" }

    /// Reply for the n-th (0-based) survey request. Safe to change while running.
    func setScript(_ newScript: @escaping (Int) -> Reply) {
        lock.lock(); script = newScript; lock.unlock()
    }

    /// Requests received so far (any path / the survey path only) and replies fully written.
    var requestCount: Int { lock.lock(); defer { lock.unlock() }; return seen.count }
    var surveyRequestCount: Int { lock.lock(); defer { lock.unlock() }; return surveyRequests }
    var repliedCount: Int { lock.lock(); defer { lock.unlock() }; return replied }
    var requests: [Seen] { lock.lock(); defer { lock.unlock() }; return seen }

    /// Starts listening; returns false when the listener could not come up within 5 s.
    @discardableResult
    func start() -> Bool {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        guard let newListener = try? NWListener(using: parameters) else { return false }
        let ready = DispatchSemaphore(value: 0)
        let readyFlag = Counter()
        newListener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled:
                if readyFlag.count == 0 { readyFlag.add(); ready.signal() }
            default: break
            }
        }
        newListener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        newListener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let bound = newListener.port else {
            newListener.cancel()
            return false
        }
        port = bound.rawValue
        listener = newListener
        return true
    }

    func stop() {
        listener?.cancel()
        listener = nil
        lock.lock()
        let open = Array(connections.values)
        connections.removeAll()
        lock.unlock()
        open.forEach { $0.cancel() }
    }

    // MARK: connections

    private func accept(_ connection: NWConnection) {
        lock.lock(); connections[ObjectIdentifier(connection)] = connection; lock.unlock()
        connection.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state {
                self?.lock.lock(); self?.connections[ObjectIdentifier(connection)] = nil; self?.lock.unlock()
            }
        }
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            var all = buffer
            if let data = data { all.append(data) }
            if let request = LocalSurveyServer.parse(all) {
                self.respond(connection, request)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receive(connection, buffer: all)
            }
        }
    }

    /// (path, body) once the head and the whole Content-Length body are in.
    private static func parse(_ data: Data) -> Seen? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let length = lines.dropFirst().compactMap { line -> Int? in
            let lower = line.lowercased()
            return lower.hasPrefix("content-length:") ? Int(lower.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) : nil
        }.first ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        let path = String(parts[1]).components(separatedBy: "?")[0]
        return Seen(path: path, body: String(decoding: body.prefix(length), as: UTF8.self))
    }

    private func respond(_ connection: NWConnection, _ request: Seen) {
        lock.lock()
        seen.append(request)
        var index = -1
        if request.path == LocalSurveyServer.surveyPath {
            index = surveyRequests
            surveyRequests += 1
        }
        let currentScript = script
        lock.unlock()
        let reply = index >= 0 ? currentScript(index) : Reply(status: 404, body: Data("not found".utf8))
        queue.asyncAfter(deadline: .now() + reply.delay) { [weak self] in
            let reason = reply.status == 200 ? "OK" : "Status"
            var out = Data("HTTP/1.1 \(reply.status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(reply.body.count)\r\nConnection: close\r\n\r\n".utf8)
            out.append(reply.body)
            connection.send(content: out, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                self?.lock.lock(); self?.replied += 1; self?.lock.unlock()
                connection.cancel()
            })
        }
    }
}
