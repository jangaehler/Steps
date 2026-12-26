import Foundation
import Network

/// Nimmt die Rückmeldung des Logins auf 127.0.0.1 entgegen.
@MainActor
final class Loopback {
    nonisolated static let port: UInt16 = 1455
    nonisolated static let path = "/auth/callback"
    nonisolated static var redirectURI: String { "http://127.0.0.1:\(port)\(path)" }

    private var listener: NWListener?
    /// Kennung des laufenden Starts; `stop()` macht wartende Versuche ungültig.
    private var run: UUID?
    private let onCallback: (URLComponents) -> Void

    init(onCallback: @escaping (URLComponents) -> Void) { self.onCallback = onCallback }

    /// Direkt nach dem Beenden ist der Port noch kurz belegt, daher mehrere Versuche.
    func start() async throws {
        stop()
        let id = UUID()
        run = id
        for attempt in 1... {
            do {
                let new = try await listen()
                guard run == id else { new.cancel(); throw CancellationError() }
                listener = new
                return
            } catch {
                guard run == id else { throw CancellationError() }
                if attempt == 10 { throw error }
                try await Task.sleep(for: .milliseconds(200))
                guard run == id else { throw CancellationError() }
            }
        }
    }

    func stop() {
        run = nil
        listener?.cancel()
        listener = nil
    }

    private func listen() async throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: Self.port)!)
        let new = try NWListener(using: parameters)
        new.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            MainActor.assumeIsolated { self?.read(connection, Data()) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) var pending = true   // alles läuft auf der Main-Queue
            new.stateUpdateHandler = { state in
                guard pending else { return }
                switch state {
                case .ready: pending = false; continuation.resume()
                case .failed(let error), .waiting(let error): pending = false; new.cancel(); continuation.resume(throwing: error)
                case .cancelled: pending = false; continuation.resume(throwing: CancellationError())
                default: break
                }
            }
            new.start(queue: .main)
        }
        return new
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                let all = buffer + (data ?? Data())
                if let end = all.range(of: Data("\r\n".utf8)) {
                    self?.answer(connection, requestLine: String(decoding: all[..<end.lowerBound], as: UTF8.self))
                } else if done || error != nil || all.count > 65_536 { connection.cancel() } else { self?.read(connection, all) }
            }
        }
    }

    private func answer(_ connection: NWConnection, requestLine: String) {
        let parts = requestLine.split(separator: " ")
        let url = parts.count > 1 ? URLComponents(string: String(parts[1])) : nil
        let match = parts.first == "GET" && url?.path == Self.path
        let body = match ? String(localized: "nutrition_login_received") : "Not found"
        let head = "HTTP/1.1 \(match ? "200 OK" : "404 Not Found")\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { [weak self] _ in
            connection.cancel()
            MainActor.assumeIsolated { if match, let url { self?.onCallback(url) } }
        })
    }
}
