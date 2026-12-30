import Foundation
import Network

/// Sadece 127.0.0.1 üzerinde dinleyen çok küçük bir HTTP sunucusu.
/// Hook betiği olayları buraya POST eder:
///   POST /event/claude   (Claude Code hook JSON'u)
///   POST /event/codex    (Codex notify JSON'u)
///   POST /event/custom   ({"kind":"done","title":"CI","message":"..."})
///   POST /limits/claude  (Claude Code statusline JSON'u; yanıt gövdesi statusline'da gösterilecek satır)
/// Her istekte X-Bud-Token başlığı doğru olmalı.
final class EventServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "bud.events")
    private let token: String
    private let onEvent: (AgentEvent) -> Void
    private let onLimits: (ClaudeLimits) -> Void
    private(set) var port: UInt16 = 0

    static let basePort: UInt16 = 47823

    init(token: String, onEvent: @escaping (AgentEvent) -> Void, onLimits: @escaping (ClaudeLimits) -> Void = { _ in }) {
        self.token = token
        self.onEvent = onEvent
        self.onLimits = onLimits
    }

    /// Port doluysa sıradaki birkaç portu dener. Başarılı portu ~/.bud/port dosyasına yazar
    /// (testlerde `writePortFile: false`, yoksa çalışan uygulamanın port dosyası bozulur).
    func start(writePortFile: Bool = true) {
        for offset in 0..<10 {
            let p = EventServer.basePort + UInt16(offset)
            if tryStart(port: p) {
                port = p
                if writePortFile { AppPaths.writePort(p) }
                NSLog("Bud: olay sunucusu 127.0.0.1:\(p) üzerinde")
                return
            }
        }
        NSLog("Bud: olay sunucusu başlatılamadı")
    }

    private func tryStart(port: UInt16) -> Bool {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
            let l = try NWListener(using: params)
            let ready = DispatchSemaphore(value: 0)
            let result = StartResult()
            l.stateUpdateHandler = { state in
                switch state {
                case .ready: result.ok = true; ready.signal()
                case .failed, .cancelled: ready.signal()
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            l.start(queue: queue)
            _ = ready.wait(timeout: .now() + 1.0)
            if result.ok {
                l.stateUpdateHandler = { state in
                    if case .failed(let err) = state { NSLog("Bud: dinleyici hatası \(err)") }
                }
                listener = l
                return true
            }
            l.cancel()
            return false
        } catch {
            return false
        }
    }

    func stop() { listener?.cancel() }

    // MARK: - Bağlantı

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }

            // Başlıklar için 64 KB pay
            if buf.count > HTTPRequest.maxBodySize + 64 * 1024 { self.respond(conn, status: "413 Payload Too Large"); return }

            let parsed: HTTPRequest?
            do { parsed = try HTTPRequest.parse(buf) } catch {
                self.respond(conn, status: "400 Bad Request"); return
            }
            if let req = parsed {
                self.process(req, conn: conn)
            } else if isComplete || error != nil {
                self.respond(conn, status: "400 Bad Request")
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    private func process(_ req: HTTPRequest, conn: NWConnection) {
        if req.method == "GET" && req.path == "/health" {
            respond(conn, status: "200 OK", body: "ok")
            return
        }
        guard req.method == "POST", req.path.hasPrefix("/event/") || req.path == "/limits/claude" else {
            respond(conn, status: "404 Not Found"); return
        }
        guard req.headers["x-bud-token"] == token else {
            respond(conn, status: "401 Unauthorized"); return
        }
        if req.path == "/limits/claude" {
            guard let limits = ClaudeLimits.parse(statusline: req.body) else {
                respond(conn, status: "400 Bad Request"); return
            }
            DispatchQueue.main.async { self.onLimits(limits) }
            respond(conn, status: "200 OK", body: limits.statusLine)
            return
        }
        let sourceName = String(req.path.dropFirst("/event/".count))
        guard let source = AgentSource(rawValue: sourceName) else {
            respond(conn, status: "404 Not Found"); return
        }
        let meta = AgentEventParser.Meta(
            cwd: req.headers["x-cwd"].flatMap { $0.isEmpty ? nil : $0 },
            termProgram: req.headers["x-term-program"].flatMap { $0.isEmpty ? nil : $0 }
        )
        if let event = AgentEventParser.parse(source: source, body: req.body, meta: meta) {
            DispatchQueue.main.async { self.onEvent(event) }
        }
        respond(conn, status: "204 No Content")
    }

    private func respond(_ conn: NWConnection, status: String, body: String = "") {
        let bytes = Data(body.utf8)
        var head = "HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: \(bytes.count)\r\n"
        if !body.isEmpty { head += "Content-Type: text/plain; charset=utf-8\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(bytes)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }
}

/// Dinleyici başladı mı? (@Sendable kapanış içinde değiştirilebilsin diye sınıf)
private final class StartResult: @unchecked Sendable { var ok = false }

/// Minimal HTTP/1.1 istek ayrıştırıcı. Başlıklar ve Content-Length kadar gövde gelince istek döner.
struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data

    /// Kabul edilen en büyük gövde (sunucu da bu sınırı aşan tamponu reddeder).
    static let maxBodySize = 2 * 1024 * 1024

    enum ParseError: Error { case invalidContentLength }

    /// Başlıklar ya da gövde henüz tamamlanmadıysa `nil`, istek geçersizse hata döner.
    static func parse(_ data: Data) throws -> HTTPRequest? {
        let sep = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: sep) else { return nil }
        guard let head = String(data: data[data.startIndex..<range.lowerBound], encoding: .utf8)
                ?? String(data: data[data.startIndex..<range.lowerBound], encoding: .isoLatin1) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let idx = line.firstIndex(of: ":") else { continue }
            let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
        // Negatif ya da devasa Content-Length aralık oluştururken çökme yaratır; geçersiz say.
        guard let length = Int(headers["content-length"] ?? "0"), (0...Self.maxBodySize).contains(length) else {
            throw ParseError.invalidContentLength
        }
        let bodyStart = range.upperBound
        guard data.endIndex - bodyStart >= length else { return nil }
        let body = data[bodyStart..<(bodyStart + length)]
        var path = String(requestLine[1])
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
        return HTTPRequest(method: String(requestLine[0]), path: path, headers: headers, body: Data(body))
    }
}
