import Foundation
import Network

/// Receives permission requests over a Unix socket only this user can open (`~/.bud/permission.sock`).
/// No network port: while Bud is closed another program could take the port and approve requests.
/// Without an answer the hook ends silently and the question stays in Claude.
final class PermissionServer: @unchecked Sendable {
    private let path: String
    private let queue = DispatchQueue(label: "bud.permission")
    private var listener: NWListener?
    private var open: [UUID: NWConnection] = [:]
    private let onRequest: @MainActor (PermissionRequest) -> Void
    /// The hook closed: it was answered in Claude or timed out.
    private let onCancel: @MainActor (UUID) -> Void

    init(path: String = AppPaths.permissionSocket.path, onRequest: @escaping @MainActor (PermissionRequest) -> Void,
         onCancel: @escaping @MainActor (UUID) -> Void) {
        self.path = path
        self.onRequest = onRequest
        self.onCancel = onCancel
    }

    func start() {
        unlink(path)
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .unix(path: path)
        guard let l = try? NWListener(using: p) else { NSLog("Bud: could not open the permission socket"); return }
        l.stateUpdateHandler = { [path] state in
            switch state {
            case .ready: chmod(path, 0o600)
            case .failed(let e): NSLog("Bud: permission socket error \(e)")
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.queue)
            self.receive(c, Data())
        }
        l.start(queue: queue)
        listener = l
    }

    func stop() {
        listener?.cancel()
        unlink(path)
    }

    /// `nil`: do not decide, leave the question in Claude.
    func answer(_ id: UUID, _ decision: PermissionRequest.Decision?) {
        queue.async {
            guard let c = self.open.removeValue(forKey: id) else { return }
            self.respond(c, decision.map(PermissionRequest.response))
        }
    }

    private func receive(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { c.cancel(); return }
            let buffer = buffer + (data ?? Data())
            guard buffer.count <= HTTPRequest.maxBodySize + 64 * 1024, let parsed = try? HTTPRequest.parse(buffer) else {
                if done || error != nil || buffer.count > HTTPRequest.maxBodySize { self.respond(c, nil) } else { self.receive(c, buffer) }
                return
            }
            guard parsed.method == "POST", let r = PermissionRequest.parse(parsed.body) else { self.respond(c, nil); return }
            self.open[r.id] = c
            self.watch(c, r.id)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onRequest(r) } }
        }
    }

    /// If the hook's connection closes before we answer, the request is dropped.
    private func watch(_ c: NWConnection, _ id: UUID) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, error in
            guard let self, self.open[id] != nil else { return }
            guard done || error != nil else { self.watch(c, id); return }
            self.open[id] = nil
            c.cancel()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onCancel(id) } }
        }
    }

    private func respond(_ c: NWConnection, _ body: String?) {
        let b = Data((body ?? "").utf8)
        let head = "HTTP/1.1 \(body == nil ? "204 No Content" : "200 OK")\r\nConnection: close\r\nContent-Length: \(b.count)\r\n\r\n"
        c.send(content: Data(head.utf8) + b, completion: .contentProcessed { _ in c.cancel() })
    }
}
