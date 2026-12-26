import Foundation
import Network

/// Nimmt die Rückmeldung des Logins auf 127.0.0.1 entgegen.
final class Loopback {
    static let port: UInt16 = 1455
    static let path = "/auth/callback"
    static var redirectURI: String { "http://127.0.0.1:\(port)\(path)" }

    private var listener: NWListener?
    private let onCallback: (URLComponents) -> Void

    init(onCallback: @escaping (URLComponents) -> Void) { self.onCallback = onCallback }

    /// Direkt nach dem Beenden ist der Port noch kurz belegt, daher mehrere Versuche.
    func start() async throws {
        stop()
        for attempt in 1... {
            do { return try await listen() } catch {
                listener = nil
                if attempt == 10 { throw error }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func listen() async throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: Self.port)!)
        let l = try NWListener(using: params)
        listener = l
        l.newConnectionHandler = { [weak self] c in
            c.start(queue: .main)
            self?.read(c, Data())
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) var pending = true   // alles läuft auf der Main-Queue
            l.stateUpdateHandler = { state in
                guard pending else { return }
                switch state {
                case .ready: pending = false; cont.resume()
                case .failed(let e), .waiting(let e): pending = false; l.cancel(); cont.resume(throwing: e)
                case .cancelled: pending = false; cont.resume(throwing: CancellationError())
                default: break
                }
            }
            l.start(queue: .main)
        }
    }

    func stop() { listener?.cancel(); listener = nil }

    private func read(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            let all = buffer + (data ?? Data())
            guard let end = all.range(of: Data("\r\n".utf8)) else {
                if done || error != nil || all.count > 65_536 { c.cancel() } else { self?.read(c, all) }
                return
            }
            let parts = String(decoding: all[..<end.lowerBound], as: UTF8.self).split(separator: " ")
            let url = parts.count > 1 ? URLComponents(string: String(parts[1])) : nil
            let match = parts.first == "GET" && url?.path == Self.path
            let body = match ? String(localized: "nutrition_login_received") : "Not found"
            let head = "HTTP/1.1 \(match ? "200 OK" : "404 Not Found")\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
            c.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in
                c.cancel()
                if match, let url { self?.onCallback(url) }
            })
        }
    }
}
