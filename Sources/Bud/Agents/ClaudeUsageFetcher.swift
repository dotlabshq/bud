import Foundation

/// Reads Claude limits with `claude -p "/usage"`.
/// This is the main source, because sessions in the Claude desktop app do not run a statusline.
/// /usage is a local command: it sends nothing to the model and uses no quota.
/// `--setting-sources ""` skips hooks and the statusline, `--no-session-persistence` leaves no record.
enum ClaudeUsageFetcher {
    /// Sample output:
    ///   Current session: 31% used · resets Nov 17 at 5:19am (Europe/Istanbul)
    ///   Current week (all models): 96% used · resets Nov 18 at 4:59pm (Europe/Istanbul)
    ///   Current week (Fable): 78% used · resets Nov 18 at 4:59pm (Europe/Istanbul)
    static func parse(_ text: String, now: Date = Date()) -> ClaudeLimits? {
        var limits = ClaudeLimits()
        let pattern = #"^\s*Current (session|week \(([^)]+)\)):\s*([0-9]+(?:\.[0-9]+)?)%\s*used(?:\s*·\s*resets\s+(.+?)(?:\s*\(([^)]+)\))?)?\s*$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return nil }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            func group(_ i: Int) -> String? {
                let r = m.range(at: i)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            guard let pct = group(3).flatMap(Double.init) else { continue }
            let reset = group(4).flatMap { parseReset($0, timeZone: group(5), now: now) }
            let window = LimitWindow(usedPercent: pct, resetsAt: reset)
            if group(1) == "session" {
                limits.fiveHour = window
            } else if let scope = group(2) {
                if scope.lowercased() == "all models" { limits.sevenDay = window }
                else { limits.models.append(.init(name: scope, window: window)) }
            }
        }
        return limits.isEmpty ? nil : limits
    }

    /// "Nov 17 at 5:19am", "Nov 17 at 5am", "5:19am" → Date (the nearest future year and day)
    static func parseReset(_ raw: String, timeZone: String?, now: Date) -> Date? {
        let tz = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.amSymbol = "am"; f.pmSymbol = "pm"
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let text = raw.trimmingCharacters(in: .whitespaces)

        for format in ["MMM d 'at' h:mma", "MMM d 'at' ha"] {
            f.dateFormat = format
            guard let d = f.date(from: text) else { continue }
            var c = cal.dateComponents([.month, .day, .hour, .minute], from: d)
            c.year = cal.component(.year, from: now)
            guard var date = cal.date(from: c) else { continue }
            // Turn of the year: if it is in the past, use next year
            if date < now.addingTimeInterval(-86400) { date = cal.date(byAdding: .year, value: 1, to: date) ?? date }
            return date
        }
        for format in ["h:mma", "ha"] {
            f.dateFormat = format
            guard let d = f.date(from: text) else { continue }
            let hm = cal.dateComponents([.hour, .minute], from: d)
            guard var date = cal.date(bySettingHour: hm.hour ?? 0, minute: hm.minute ?? 0, second: 0, of: now) else { continue }
            if date < now { date = cal.date(byAdding: .day, value: 1, to: date) ?? date }
            return date
        }
        return nil
    }

    /// A GUI app has a limited PATH; look for claude in the usual places, then in the login shell.
    static func locateClaude() -> String? {
        let home = AppPaths.home.path
        let candidates = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                          "\(home)/.claude/local/claude", "\(home)/.npm-global/bin/claude"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        guard let out = run(shell, ["-lc", "command -v claude"], timeout: 10)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !out.isEmpty, FileManager.default.isExecutableFile(atPath: out) else { return nil }
        return out
    }

    enum FetchError: Error, LocalizedError {
        case notFound, failed, unparsable(String)
        var errorDescription: String? {
            switch self {
            case .notFound: return L("the claude command was not found", "claude komutu bulunamadı")
            case .failed: return L("claude /usage could not run", "claude /usage çalıştırılamadı")
            case .unparsable(let s): return L("Unexpected /usage output: \(s.prefix(120))", "Beklenmeyen /usage çıktısı: \(s.prefix(120))")
            }
        }
    }

    /// Runs in the background; the result arrives on the main thread.
    static func fetch(completion: @escaping @MainActor (Result<ClaudeLimits, FetchError>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let result: Result<ClaudeLimits, FetchError>
            if let claude = cachedClaudePath ?? locateClaude() {
                cachedClaudePath = claude
                // Working directory ~/.bud: the session watcher ignores sessions in this folder
                AppPaths.ensureSupportDir()
                if let out = run(claude, ["-p", "/usage", "--no-session-persistence", "--setting-sources", ""],
                                 timeout: 45, cwd: AppPaths.supportDir) {
                    result = parse(out).map { .success($0) } ?? .failure(.unparsable(out))
                } else {
                    result = .failure(.failed)
                }
            } else {
                result = .failure(.notFound)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    nonisolated(unsafe) private static var cachedClaudePath: String?

    /// Runs the command and returns stdout + stderr; terminates it on timeout.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval, cwd: URL? = nil) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        env["NO_COLOR"] = "1"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        return String(decoding: data, as: UTF8.self)
    }
}
