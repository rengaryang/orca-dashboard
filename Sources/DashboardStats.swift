import Foundation

struct ModelUsage: Identifiable {
    var id: String; var model: String; var provider: String; var host: String
    var input: Double; var output: Double; var cache: Double; var total: Double
}
struct DailyUsage: Identifiable { var id: String { day }; var day: String; var tokens: Double }
struct QuotaWindow: Identifiable {
    var id: String; var provider: String; var host: String; var label: String
    var used: Double; var resetsAt: Date?; var updatedAt: Date?
}
struct TaskStats: Identifiable {
    var id: String; var bot: String; var host: String
    var running: Int = 0; var waiting: Int = 0; var completed: Int = 0; var failed: Int = 0; var other: Int = 0
    var error: String?
    var total: Int { running + waiting + completed + failed + other }
}
struct AnalyticsSnapshot {
    var range = "7d"
    var totalTokens: Double?
    var models: [ModelUsage] = []
    var daily: [DailyUsage] = []
    var quotas: [QuotaWindow] = []
    var tasks: [TaskStats] = []
    var notes: [String] = []
    var fetchedAt: Date?
    var providerCoverage = 0
}
private func s(_ x: Any?) -> String { x as? String ?? "" }
private func n(_ x: Any?) -> Double { (x as? NSNumber)?.doubleValue ?? 0 }
private func ms(_ x: Any?) -> Date? { guard let x = x as? NSNumber else { return nil }; return Date(timeIntervalSince1970:x.doubleValue / 1000) }

enum AnalyticsParser {
    static func tokenTotal(_ row: [String:Any], provider: String) -> Double {
        // Cached/reasoning tokens are subsets for Codex/OpenCode/Muse. Never add twice.
        if let total = row["totalTokens"] as? NSNumber { return total.doubleValue }
        if provider == "claudeUsage" { return n(row["inputTokens"]) + n(row["outputTokens"]) + n(row["cacheReadTokens"]) + n(row["cacheWriteTokens"]) }
        return n(row["inputTokens"]) + n(row["outputTokens"])
    }
    static func append(_ r: [String:Any], host: String, to result: inout AnalyticsSnapshot) {
        for p in r["usage"] as? [[String:Any]] ?? [] {
            let name = s(p["provider"])
            if let e = p["error"] as? String { result.notes.append(host + " / " + name + "：统计不可用（" + e + "）"); continue }
            let scan = p["scanState"] as? [String:Any] ?? [:]
            guard scan["enabled"] as? Bool == true else { result.notes.append(host + " / " + name + "：Orca 未启用 Token 采集"); continue }
            guard scan["lastScanCompletedAt"] is NSNumber, let summary = p["summary"] as? [String:Any] else { result.notes.append(host + " / " + name + "：尚无已完成扫描"); continue }
            result.providerCoverage += 1
            result.totalTokens = (result.totalTokens ?? 0) + tokenTotal(summary,provider:name)
            for m in p["models"] as? [[String:Any]] ?? [] {
                result.models.append(ModelUsage(id:host + ":" + name + ":" + s(m["key"]),model:s(m["label"]),provider:name,host:host,
                    input:n(m["inputTokens"]),output:n(m["outputTokens"]),cache:n(m["cacheReadTokens"] ?? m["cachedInputTokens"]),total:tokenTotal(m,provider:name)))
            }
            for d in p["daily"] as? [[String:Any]] ?? [] { result.daily.append(DailyUsage(day:s(d["day"]),tokens:tokenTotal(d,provider:name))) }
            if let error = scan["lastScanError"] as? String { result.notes.append(host + " / " + name + "：上次扫描异常 " + error) }
        }
        if let rates = r["rateLimits"] as? [String:Any] {
            for (key,value) in rates.sorted(by: { $0.key < $1.key }) {
                guard let q = value as? [String:Any], q["provider"] is String else { continue }
                let provider = s(q["provider"])
                if s(q["status"]) != "ok" { continue }
                for (field,label) in [("session","会话窗口"),("weekly","每周窗口"),("monthly","每月窗口")] {
                    guard let w = q[field] as? [String:Any], let value = w["usedPercent"] as? NSNumber else { continue }
                    result.quotas.append(QuotaWindow(id:host + ":" + key + ":" + field,provider:provider,host:host,label:label,used:value.doubleValue,resetsAt:ms(w["resetsAt"]),updatedAt:ms(q["updatedAt"])))
                }
            }
        } else { result.notes.append(host + "：额度快照不可用") }
    }
    static func task(_ r: [String:Any], bot: BotRow) -> TaskStats {
        var result = TaskStats(id:bot.id,bot:bot.name,host:bot.host)
        guard let items = r["items"] as? [[String:Any]] else { result.error = "任务列表不可用"; return result }
        var seen = Set<String>()
        for item in items {
            let id = s(item["id"]); if !id.isEmpty && !seen.insert(id).inserted { continue }
            switch s(item["state"]) {
            case "running","working","starting": result.running += 1
            case "waiting","blocked","pending","queued": result.waiting += 1
            case "completed","done","succeeded": result.completed += 1
            case "failed","error","cancelled","canceled","abandoned": result.failed += 1
            default: result.other += 1
            }
        }
        return result
    }
}
final class AnalyticsLoader {
    private let cli = CLIClient(timeout:10)
    func load(snapshot: DashboardSnapshot,range: String) -> AnalyticsSnapshot {
        var result = AnalyticsSnapshot(); result.range = range
        for host in snapshot.hosts where host.reachable {
            do { let r = try readBridge(host:host.name,range:range); AnalyticsParser.append(r,host:host.name,to:&result) }
            catch { result.notes.append(host.name + "：统计接口不可用（" + error.localizedDescription + "）") }
        }
        for bot in snapshot.bots where snapshot.host(bot.host)?.reachable == true {
            do { result.tasks.append(AnalyticsParser.task(try cli.call(["bot","work","list","--bot",bot.name],host:bot.host),bot:bot)) }
            catch { result.tasks.append(TaskStats(id:bot.id,bot:bot.name,host:bot.host,error:error.localizedDescription)) }
        }
        let grouped = Dictionary(grouping:result.daily,by: \.day)
        result.daily = grouped.keys.sorted().map { DailyUsage(day:$0,tokens:grouped[$0]!.reduce(0) { $0 + $1.tokens }) }
        result.models.sort { $0.total > $1.total }
        let providers = Set(snapshot.workspaces.flatMap(\.allAgents).map(\.provider))
        if providers.contains("omp") { result.notes.insert("OMP 不在 Orca 的 Token 统计提供商列表中；不能将其上下文长度当作累计用量。",at:0) }
        result.fetchedAt = Date(); return result
    }
    private func readBridge(host: String,range: String) throws -> [String:Any] {
        let resources = Bundle.main.resourceURL!
        let bridge = resources.appendingPathComponent("orca-stats.cjs")
        guard FileManager.default.fileExists(atPath:bridge.path) else { throw AdapterError(message:"缺少统计桥接脚本") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath:"/Applications/Orca.app/Contents/MacOS/Orca")
        p.arguments = [bridge.path,host,range]
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ORCA_") }
        env["ELECTRON_RUN_AS_NODE"] = "1"; p.environment = env
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value:0); p.terminationHandler = { _ in done.signal() }
        try p.run()
        let data = AnalyticsBuffer(); let read = DispatchGroup(); read.enter()
        DispatchQueue.global(qos:.utility).async { data.set(pipe.fileHandleForReading.readDataToEndOfFile()); read.leave() }
        if done.wait(timeout:.now() + 15) == .timedOut { p.terminate(); if done.wait(timeout:.now()+1) == .timedOut { kill(p.processIdentifier,SIGKILL) }; throw AdapterError(message:"统计查询超时") }
        guard read.wait(timeout:.now()+2) == .success else { throw AdapterError(message:"统计输出超时") }
        return try SnapshotParser.result(data.get())
    }
}
private final class AnalyticsBuffer {
    private let lock = NSLock(); private var data = Data()
    func set(_ x: Data) { lock.lock(); data = x; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}
