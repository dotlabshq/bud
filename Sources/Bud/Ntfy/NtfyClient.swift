import Foundation

/// Gelen bir mesaj ve ait olduğu abonelik.
struct NtfyItem: Equatable {
    var subscriptionId: String
    var source: String
    var muted: Bool
    var message: NtfyMessage
    var unread = true
}

/// Birden çok ntfy sunucusuna / konusuna aynı anda abone olur (her abonelik için bir `/json` akışı).
/// Koparsa artan aralıklarla yeniden bağlanır ve arada kaçan mesajları sunucunun önbelleğinden alır.
@MainActor
final class NtfyClient {
    enum Status: Equatable {
        case connecting, connected, unauthorized
        case failed(String)

        var label: String {
            switch self {
            case .connecting: return "bağlanıyor"
            case .connected: return "bağlı"
            case .unauthorized: return "erişim reddedildi"
            case .failed(let why): return why
            }
        }
    }

    static let historyLimit = 30
    private static let defaultsKey = "ntfySubscriptions"

    private(set) var subscriptions: [NtfySubscription]
    private(set) var status: [String: Status] = [:]
    private(set) var history: [NtfyItem] = []       // yeniden eskiye; diske yazılmaz

    /// Kısa sürede gelen mesajlar tek seferde bildirilir (ör. uykudan uyanınca).
    var onMessages: (([NtfyItem]) -> Void)?
    var onChange: (() -> Void)?

    private let defaults: UserDefaults
    private let tokens: NtfyTokenStore
    private let session: URLSession
    private var tasks: [String: Task<Void, Never>] = [:]
    private var batch: [NtfyItem] = []
    private var flush: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, tokens: NtfyTokenStore = .keychain) {
        self.defaults = defaults
        self.tokens = tokens
        subscriptions = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([NtfySubscription].self, from: $0) } ?? []
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120               // sunucu 45 sn'de bir keepalive yollar
        c.timeoutIntervalForResource = 7 * 24 * 3600
        c.httpMaximumConnectionsPerHost = 64            // her abonelik bir bağlantıyı açık tutar
        session = URLSession(configuration: c)
    }

    var unreadCount: Int { history.filter { $0.unread && !$0.muted }.count }

    // MARK: - Abonelikler

    func start() { subscriptions.forEach { connect($0.id) } }

    func contains(server: String, topic: String) -> Bool {
        subscriptions.contains { $0.server == server && $0.topic == topic }
    }

    func add(server: String, topic: String, name: String?, token: String?) throws {
        var sub = NtfySubscription(server: server, topic: topic, name: name, lastTime: Int(Date().timeIntervalSince1970))
        if let token {
            try tokens.save(sub.id, token)
            sub.hasToken = true
        }
        subscriptions.append(sub)
        persist()
        connect(sub.id)
    }

    func remove(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
        if subscriptions.first(where: { $0.id == id })?.hasToken == true { tokens.delete(id) }
        subscriptions.removeAll { $0.id == id }
        history.removeAll { $0.subscriptionId == id }
        batch.removeAll { $0.subscriptionId == id }
        status[id] = nil
        persist()
        onChange?()
    }

    func toggleMuted(_ id: String) {
        guard let i = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[i].muted.toggle()
        for n in history.indices where history[n].subscriptionId == id { history[n].muted = subscriptions[i].muted }
        persist()
        onChange?()
    }

    func markAllRead() {
        guard history.contains(where: \.unread) else { return }
        for n in history.indices { history[n].unread = false }
        onChange?()
    }

    /// Mac uykudan uyanınca eski bağlantılar ölü olabilir; zaman aşımını beklemeden yenile.
    func reconnectAll() { start() }

    func reconnect(_ id: String) { connect(id) }

    // MARK: - Bağlantı

    private func connect(_ id: String) {
        tasks[id]?.cancel()
        status[id] = .connecting
        tasks[id] = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let result = await self?.streamOnce(id) else { return }
                if Task.isCancelled { return }
                failures = result.opened ? 1 : failures + 1
                self?.setStatus(id, result.status)
                try? await Task.sleep(for: .seconds(max(result.minimumWait, Self.backoff(failures: failures))))
            }
        }
        onChange?()
    }

    /// 2, 4, 8 … en fazla 300 sn.
    nonisolated static func backoff(failures: Int) -> Double { min(300, pow(2, Double(min(max(failures, 1), 10)))) }

    private struct StreamEnd {
        var status: Status
        var opened = false
        var minimumWait = 0.0
    }

    /// Akış kapanana kadar okur. Abonelik silindiyse `nil`.
    private func streamOnce(_ id: String) async -> StreamEnd? {
        guard let sub = subscriptions.first(where: { $0.id == id }), let url = sub.streamURL else { return nil }
        var req = URLRequest(url: url)
        if sub.hasToken {
            let read = tokens.read
            // Anahtar Zinciri izin penceresi açabilir; arayüzü kilitlemesin
            guard let token = await Task.detached(operation: { read(id) }).value else {
                return StreamEnd(status: .failed("erişim anahtarı okunamadı"), minimumWait: 300)
            }
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        var opened = false
        do {
            let (bytes, response) = try await session.bytes(for: req, delegate: SameHostRedirects())
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: break
            case 401, 403: return StreamEnd(status: .unauthorized, minimumWait: 300)
            case 429: return StreamEnd(status: .failed("sunucu sınırı aşıldı"), minimumWait: 60)
            case let code: return StreamEnd(status: .failed("sunucu hatası \(code)"))
            }
            for try await line in bytes.lines {
                try Task.checkCancellation()
                switch NtfyEvent.parse(line) {
                case .open: opened = true; setStatus(id, .connected)
                case .message(let m): receive(m, for: id)
                case .other: break
                case nil: return StreamEnd(status: .failed("ntfy sunucusu değil"), opened: opened, minimumWait: 60)
                }
            }
            return StreamEnd(status: .failed("bağlantı kapandı"), opened: opened)
        } catch {
            return StreamEnd(status: .failed("bağlanılamadı"), opened: opened)
        }
    }

    private func setStatus(_ id: String, _ s: Status) {
        guard status[id] != s else { return }
        status[id] = s
        onChange?()
    }

    private func receive(_ m: NtfyMessage, for id: String) {
        guard let i = subscriptions.firstIndex(where: { $0.id == id }), subscriptions[i].markSeen(m) else { return }
        persist()
        let item = NtfyItem(subscriptionId: id, source: subscriptions[i].displayName, muted: subscriptions[i].muted, message: m)
        history = Array(([item] + history).prefix(Self.historyLimit))
        batch.append(item)
        if flush == nil {
            flush = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                let items = self.batch
                self.batch = []
                self.flush = nil
                if !items.isEmpty { self.onMessages?(items) }
            }
        }
        onChange?()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(subscriptions), forKey: Self.defaultsKey)
    }
}

/// Yönlendirme başka bir sunucuya (ya da https'ten http'ye) giderse izlemez; erişim anahtarı sızmasın.
private final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let from = task.originalRequest?.url, to = request.url
        let same = from?.host == to?.host && (from?.scheme == to?.scheme || to?.scheme == "https")
        completionHandler(same ? request : nil)
    }
}
