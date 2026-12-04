import Foundation

// Automatic collection uses a narrow read-only CLI allowlist. User replies use a separate interaction bridge.
enum Activity: String, Codable {
    case working, attention, error, done, idle, unknown
    static func from(_ raw: String?) -> Activity {
        switch raw?.lowercased() {
        case "working", "running", "thinking", "starting", "busy", "tool-running": return .working
        case "blocked", "waiting", "needs-input", "permission-pending", "waiting-for-input": return .attention
        case "error", "failed", "crashed": return .error
        case "done", "completed", "success": return .done
        case "inactive", "idle", "ready", "stopped": return .idle
        default: return .unknown
        }
    }
    var title: String {
        switch self { case .working: return "执行中"; case .attention: return "待处理"; case .error: return "异常"; case .done: return "已完成"; case .idle: return "空闲"; case .unknown: return "未知" }
    }
    var rank: Int {
        switch self { case .attention: return 0; case .working: return 1; case .error: return 2; case .unknown: return 3; case .done: return 4; case .idle: return 5 }
    }
    static func aggregate(_ states: [Activity], fallback: Activity = .unknown) -> Activity {
        states.min { $0.rank < $1.rank } ?? fallback
    }
}
struct AgentRow: Identifiable, Codable {
    var id: String
    var name: String
    var provider: String
    var activity: Activity
    var rawState: String
    var task: String
    var reply: String = ""
    var outcome: String = ""
    var fullReply: Bool = false
    var tool: String
    var updatedAt: Date?
    var children: [AgentRow]
    var replyNeeded = false
    var replyCheckError: String? = nil
    var flattened: [AgentRow] { [self] + children.flatMap(\.flattened) }
}
struct WorkspaceRow: Identifiable, Codable {
    var id: String
    var host: String
    var name: String
    var repo: String
    var path: String
    var branch: String
    var bot: String?
    var isBotHome: Bool
    var isActive: Bool
    var unread: Bool
    var workflowStatus: String
    var activity: Activity
    var rawState: String
    var agents: [AgentRow]
    var terminalCount: Int
    var updatedAt: Date?
    var latestAgent: AgentRow? { allAgents.max { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) } }
    var allAgents: [AgentRow] { agents.flatMap(\.flattened) }
}
struct ConversationSummary: Codable {
    var sessionId: String
    var title: String
    var asked: String
    var said: String
    var updatedAt: Date?
    var fullReply: Bool = false
}
struct BotRow: Identifiable, Codable {
    var id: String
    var name: String
    var provider: String
    var host: String
    var paused: Bool
    var chatCount: Int?
    var conversation: ConversationSummary? = nil
    var conversationError: String? = nil
}
struct HostSnapshot: Identifiable, Codable {
    var id: String { name }
    var name: String
    var workspaces: [WorkspaceRow]
    var fetchedAt: Date?
    var error: String?
    var truncated: Bool
    var reachable: Bool { error == nil && fetchedAt != nil }
}
struct RuntimeSummary: Codable {
    var running: Bool
    var reachable: Bool
    var state: String
    var version: String
}
struct DashboardSnapshot: Codable {
    var runtime: RuntimeSummary?
    var runtimeError: String?
    var bots: [BotRow] = []
    var botError: String?
    var botsFetchedAt: Date?
    var hosts: [HostSnapshot] = []
    var discoveryError: String?
    var completedAt: Date?
    var workspaces: [WorkspaceRow] { hosts.flatMap(\.workspaces) }
    func host(_ name: String) -> HostSnapshot? { hosts.first { $0.name == name } }
    func botWorkspaces(_ bot: BotRow) -> [WorkspaceRow] {
        workspaces.filter { $0.host == bot.host && $0.bot == bot.name }
    }
    func botActivity(_ bot: BotRow) -> Activity {
        guard host(bot.host)?.reachable == true else { return .unknown }
        let w = botWorkspaces(bot)
        if w.contains(where:{ $0.allAgents.contains(where: { $0.replyNeeded }) }) { return .attention }
        return Activity.aggregate(w.map(\.activity), fallback: host(bot.host)?.truncated == true ? .unknown : .idle)
    }
}
extension DashboardSnapshot {
    func conversation(for bot: BotRow) -> ConversationSummary? {
        let botAgents = botWorkspaces(bot).flatMap(\.allAgents)
        let awaiting = botAgents.filter { $0.replyNeeded || $0.activity == .attention }
        let agent = (awaiting.isEmpty ? botAgents : awaiting).max { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) }
        let workspaceConversation = agent.map { ConversationSummary(sessionId: $0.id, title: $0.name, asked: $0.task, said: $0.reply, updatedAt: $0.updatedAt, fullReply: $0.fullReply) }
        if let agent,agent.replyNeeded { return workspaceConversation }
        let candidates = [bot.conversation, workspaceConversation].compactMap { $0 }
        return candidates.max { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) }
    }
}
struct CompletionNotice: Identifiable {
    var id: String
    var botId: String
    var botName: String
    var host: String
    var workspace: String
    var conversation: ConversationSummary
    var failed: Bool
    var receivedAt: Date
    var readError: String? = nil
}
// Keeps the last successful observation across outages. Never interprets missing rows as done.
final class CompletionTracker {
    private var previous: [String: [String: AgentRow]] = [:]
    private var pending: [String: [String: (AgentRow, String)]] = [:]
    private var delivered = Set<String>()
    func observe(_ snapshot: DashboardSnapshot) -> [CompletionNotice] {
        var notices: [CompletionNotice] = []
        for bot in snapshot.bots where snapshot.host(bot.host)?.reachable == true {
            let workspaces = snapshot.botWorkspaces(bot)
            var current: [String: AgentRow] = [:]
            var workspaceNames: [String: String] = [:]
            for w in workspaces { for a in w.allAgents { current[a.id] = a; workspaceNames[a.id] = w.name } }
            guard let old = previous[bot.id] else { previous[bot.id] = current; continue }
            for a in current.values where a.activity == .done || a.activity == .error {
                guard let before = old[a.id] else { continue }
                let transitioned = before.activity == .working || before.activity == .attention
                let newSettledTurn = before.activity == .done && a.activity == .done &&
                    (a.updatedAt ?? .distantPast) > (before.updatedAt ?? .distantPast) && !a.reply.isEmpty && a.reply != before.reply
                if transitioned || newSettledTurn { pending[bot.id, default: [:]][a.id] = (a, workspaceNames[a.id] ?? "") }
            }
            // Still working or waiting on another session: do not claim the whole bot finished.
            let inProgress = workspaces.contains { $0.activity == .working || $0.activity == .attention || $0.activity == .unknown } || current.values.contains { $0.activity == .working || $0.activity == .attention }
            if !inProgress, let settled = pending[bot.id], !settled.isEmpty,
               settled.keys.allSatisfy({ current[$0]?.activity == .done || current[$0]?.activity == .error }) {
                let ordered = settled.values.sorted { ($0.0.updatedAt ?? .distantPast) > ($1.0.updatedAt ?? .distantPast) }
                if let latest = ordered.first {
                    let a = latest.0
                    let key = bot.id + ":" + a.id + ":" + String((a.updatedAt ?? .distantPast).timeIntervalSince1970)
                    if delivered.insert(key).inserted {
                        notices.append(CompletionNotice(id: key,botId: bot.id,botName: bot.name,host: bot.host,workspace: latest.1,
                            conversation: ConversationSummary(sessionId: a.id,title: a.name,asked: a.task,said: a.reply,updatedAt: a.updatedAt),
                            failed: settled.values.contains { $0.0.activity == .error || $0.0.outcome == "failure" },receivedAt: Date()))
                    }
                    pending[bot.id] = nil
                }
            }
            previous[bot.id] = current
        }
        return notices
    }
}
struct AdapterError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
private func text(_ value: Any?) -> String { value as? String ?? "" }
private func bool(_ value: Any?) -> Bool { value as? Bool ?? false }
private func number(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }
private func timestamp(_ value: Any?) -> Date? {
    if let n = value as? NSNumber, n.doubleValue > 0 { return Date(timeIntervalSince1970: n.doubleValue / 1000) }
    if let s = value as? String { return ISO8601DateFormatter().date(from: s) }
    return nil
}
private func firstText(_ values: Any?...) -> String { values.map(text).first { !$0.isEmpty } ?? "" }
private func recentQuestion(_ agent: [String: Any]) -> String {
    let prompt = text(agent["prompt"])
    if prompt.hasPrefix("You are working inside Orca") {
        if let range = prompt.range(of:"=== TASK ===") { return String(prompt[range.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines) }
        return text(agent["taskTitle"])
    }
    return firstText(agent["prompt"],agent["taskTitle"])
}

enum ReplyNeedDetector {
    // Explicit requests in the current assistant reply only. This is a hint,
    // never a provider permission decision or synthetic set of choices.
    static func needsReply(_ reply:String) -> Bool {
        let tail = String(reply.suffix(2200))
            .replacingOccurrences(of:#"```[\s\S]*?```"#,with:"",options:.regularExpression)
        let patterns = [
            #"(?:等你|等待你|等您|等待您|需要你|需要您|请你|请您).{0,14}(?:确认|授权|批准|选择|回复|回答|点头)"#,
            #"(?:需|需要).{0,8}(?:点头|确认|授权).{0,6}(?:才|后).{0,4}(?:动|执行|继续)"#,
            #"(?:授权|确认).{0,24}(?:等你选|等待选择|等待回复)"#,
            #"(?:要不要|是否授权|是否允许|是否同意|你希望|你想先|请选择|请回复|可以继续吗|是否继续)"#,
            #"(?i)(?:awaiting|waiting for|need|please provide).{0,20}(?:your approval|your confirmation|your input|your reply)"#,
            #"(?i)(?:would you like me to|shall I proceed|may I proceed|do you want me to)"#
        ]
        return patterns.contains { tail.range(of:$0,options:.regularExpression) != nil }
    }
    static func currentReply(_ r:[String:Any]) -> String? {
        guard Activity.from(r["state"] as? String) == .done,
              let entries = r["entries"] as? [[String:Any]] else { return nil }
        let messages = entries.filter { $0["kind"] as? String == "message" && $0["text"] is String }
        guard let last = messages.last,last["role"] as? String == "assistant",last["shortened"] as? Bool != true else { return nil }
        return last["text"] as? String
    }
}

enum SnapshotParser {
    static func result(_ data: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AdapterError(message: "Orca 返回了无效 JSON")
        }
        guard root["ok"] as? Bool == true else {
            let e = root["error"] as? [String: Any] ?? [:]
            throw AdapterError(message: firstText(e["message"], root["message"], "Orca 查询失败"))
        }
        guard let r = root["result"] as? [String: Any] else { throw AdapterError(message: "缺少 Orca result 字段") }
        return r
    }
    static func agents(_ rows: [[String: Any]]) -> [AgentRow] {
        rows.enumerated().map { index, a in
            let raw = text(a["state"])
            return AgentRow(id: firstText(a["orcaSessionId"], a["paneKey"], "agent-\(index)"),
                            name: firstText(a["displayName"], a["conversationName"], a["agentType"], "Agent"),
                            provider: firstText(a["agentType"], a["agent"]), activity: .from(raw), rawState: raw,
                            task: recentQuestion(a), reply: text(a["lastAssistantMessage"]),
                            outcome: text((a["mainAgent"] as? [String: Any])?["outcome"]), tool: text(a["toolName"]),
                            updatedAt: timestamp(a["updatedAt"] ?? a["stateStartedAt"]),
                            children: agents(a["children"] as? [[String: Any]] ?? []))
        }
    }
    static func workspaces(_ r: [String: Any], host: String) throws -> [WorkspaceRow] {
        guard let rows = r["worktrees"] as? [[String: Any]] else { throw AdapterError(message: "缺少 worktrees 列表；可能需要更新 Orca") }
        return rows.filter { !bool($0["isArchived"]) }.enumerated().map { index, w in
            let a = agents(w["agents"] as? [[String: Any]] ?? [])
            let raw = firstText(w["sidebarStatus"], w["status"])
            // sidebarStatus is Orca's authoritative summary (includes background workers).
            let summary = Activity.from(raw)
            let observed = Activity.aggregate(a.flatMap(\.flattened).map(\.activity), fallback: summary)
            let activity = Activity.aggregate([summary, observed].filter { $0 != .unknown }, fallback: .unknown)
            let name = firstText(w["displayName"], w["branch"], w["repo"], "工作区")
            let id = firstText(w["worktreeId"], w["id"], w["path"], "workspace-\(index)")
            let botName = text(w["bot"])
            return WorkspaceRow(id: host + ":" + id, host: host, name: name, repo: text(w["repo"]),
                                path: text(w["path"]), branch: text(w["branch"]).replacingOccurrences(of: "refs/heads/", with: ""),
                                bot: botName.isEmpty ? nil : botName, isBotHome: bool(w["botHome"]),
                                isActive: bool(w["isActive"]), unread: bool(w["unread"]),
                                workflowStatus: text(w["workspaceStatus"]), activity: activity, rawState: raw,
                                agents: a, terminalCount: number(w["liveTerminalCount"]), updatedAt: timestamp(w["lastActivityAt"]))
        }
    }
    static func latestChat(_ r: [String: Any]) throws -> ConversationSummary? {
        guard let rows = r["chats"] as? [[String: Any]] else { throw AdapterError(message: "缺少 chats 列表") }
        return rows.filter { !bool($0["closed"]) }.map { c in
            ConversationSummary(sessionId: text(c["id"]),title: text(c["title"]),asked: text(c["lastAsked"]),said: text(c["lastSaid"]),updatedAt: timestamp(c["lastActivityAt"]))
        }.max { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) }
    }
    static func fullConversation(_ r: [String: Any], fallback: ConversationSummary) throws -> ConversationSummary {
        guard Activity.from(text(r["state"])) != .working && Activity.from(text(r["state"])) != .attention else { throw AdapterError(message:"会话已开始新一轮，保留完成时的结果摘要") }
        guard let entries = r["entries"] as? [[String: Any]] else { throw AdapterError(message: "缺少对话 entries") }
        var result = fallback
        let messages = entries.filter { text($0["kind"]) == "message" }
        if let assistant = messages.last(where: { text($0["role"]) == "assistant" && !text($0["text"]).isEmpty }) {
            result.said = text(assistant["text"]); result.fullReply = true
        }
        if let user = messages.last(where: { text($0["role"]) == "user" && !text($0["text"]).isEmpty }) { result.asked = recentQuestion(["prompt":user["text"] ?? ""]) }
        return result
    }
    static func bots(_ r: [String: Any]) throws -> [BotRow] {
        guard let rows = r["bots"] as? [[String: Any]] else { throw AdapterError(message: "缺少 bots 列表；可能需要更新 Orca") }
        return rows.enumerated().map { index, b in
            let server = b["server"] as? [String: Any] ?? [:]
            let chats = b["chats"] as? [String: Any] ?? [:]
            let host = firstText(server["on"], server["name"], "local")
            return BotRow(id: host + ":" + firstText(b["id"], b["name"], "bot-\(index)"), name: text(b["name"]),
                          provider: text(b["agent"]), host: host, paused: bool(b["paused"]),
                          chatCount: (chats["count"] as? NSNumber)?.intValue)
        }
    }
}

final class CLIClient {
    let executable: String
    let timeout: TimeInterval
    private let lock = NSLock()
    private var active: [UUID: Process] = [:]
    init(executable: String? = nil, timeout: TimeInterval = 7) {
        let candidates = [executable, ProcessInfo.processInfo.environment["ORCA_DASHBOARD_CLI"], "/usr/local/bin/orca", "/opt/homebrew/bin/orca", NSHomeDirectory() + "/.local/bin/orca"].compactMap { $0 }
        self.executable = candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/local/bin/orca"
        self.timeout = timeout
    }
    func cancelAll() {
        lock.lock(); let processes = Array(active.values); lock.unlock()
        processes.filter(\.isRunning).forEach { $0.terminate() }
    }
    func call(_ args: [String], host: String = "local") throws -> [String: Any] {
        let allowed = [["status"], ["bot", "list"], ["environment", "list"], ["worktree", "ps", "--limit", "200"]]
        let safeChat = args.count == 4 && Array(args.prefix(3)) == ["bot", "chats", "--bot"] && !args[3].isEmpty
        let safeRead = args.count == 5 && Array(args.prefix(2)) == ["agent", "read"] && args[3] == "--limit" && args[4] == "100"
        let safeWork = args.count == 5 && Array(args.prefix(4)) == ["bot","work","list","--bot"] && !args[4].isEmpty
        guard allowed.contains(args) || safeChat || safeRead || safeWork else { throw AdapterError(message: "仪表盘拒绝执行非只读命令") }
        let p = Process(); p.executableURL = URL(fileURLWithPath: executable)
        // environment list is local metadata discovery and rejects --environment local.
        p.arguments = args + (args == ["environment", "list"] ? ["--json"] : ["--environment", host, "--json"])
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ORCA_") }
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let output = Pipe(); let errors = Pipe(); p.standardOutput = output; p.standardError = errors
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        let key = UUID()
        do { try p.run() } catch { throw AdapterError(message: "找不到或无法启动 Orca CLI") }
        lock.lock(); active[key] = p; lock.unlock()
        defer { lock.lock(); active.removeValue(forKey: key); lock.unlock() }
        // Drain stdout/stderr concurrently: a worktree inventory can exceed pipe capacity.
        let readQueue = DispatchQueue(label: "orca.dashboard.pipe.\(key)", attributes: .concurrent)
        let reads = DispatchGroup()
        let buffer = DataBuffer()
        reads.enter(); readQueue.async { buffer.setOut(output.fileHandleForReading.readDataToEndOfFile()); reads.leave() }
        reads.enter(); readQueue.async { _ = errors.fileHandleForReading.readDataToEndOfFile(); reads.leave() }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            if p.isRunning { p.terminate() }
            if done.wait(timeout: .now() + 1) == .timedOut, p.isRunning { kill(p.processIdentifier, SIGKILL) }
            _ = reads.wait(timeout: .now() + 1)
            throw AdapterError(message: "查询超时（\(Int(timeout)) 秒），将自动重试")
        }
        guard reads.wait(timeout: .now() + 2) == .success else { throw AdapterError(message: "读取 Orca 输出超时") }
        let data = buffer.getOut()
        guard !data.isEmpty else { throw AdapterError(message: "Orca 未返回数据（退出码 \(p.terminationStatus)）") }
        return try SnapshotParser.result(data)
    }
}
private final class DataBuffer {
    private let lock = NSLock(); private var out = Data()
    func setOut(_ d: Data) { lock.lock(); out = d; lock.unlock() }
    func getOut() -> Data { lock.lock(); defer { lock.unlock() }; return out }
}

final class SnapshotLoader {
    let cli: CLIClient
    private var discoveryAt: Date?
    private var knownHosts = ["local"]
    private var cachedBots: [BotRow] = []
    private var botsAt: Date?
    private var rosterError: String?
    private var discoveryError: String?
    private var replyChecks: [String:(signature:String,reply:String?,checkedAt:Date,error:Bool)] = [:]
    init(cli: CLIClient = CLIClient()) { self.cli = cli }
    // Called on a single serial background queue; CLI inventory queries run with concurrency <= 3.
    func load(previous: DashboardSnapshot, forceDiscovery: Bool = false) -> DashboardSnapshot {
        var next = previous
        do {
            let r = try cli.call(["status"])
            let app = r["app"] as? [String: Any] ?? [:]; let runtime = r["runtime"] as? [String: Any] ?? [:]
            next.runtime = RuntimeSummary(running: bool(app["running"]), reachable: bool(runtime["reachable"]), state: text(runtime["state"]), version: text(runtime["appVersion"]))
            next.runtimeError = next.runtime?.reachable == true ? nil : "本机 Orca Runtime 未就绪"
        } catch { next.runtimeError = error.localizedDescription; next.runtime = nil }
        if next.runtimeError != nil {
            next.hosts = previous.hosts.map { h in var h = h; h.error = "本机 Runtime 不可达；保留上次快照"; return h }
            next.botError = "本机 Runtime 不可达；Bot 名册为上次快照"
            next.completedAt = Date(); return next
        }
        if forceDiscovery || discoveryAt == nil || Date().timeIntervalSince(discoveryAt!) > 60 {
            do {
                let r = try cli.call(["environment", "list"])
                guard let environments = r["environments"] as? [[String: Any]] else { throw AdapterError(message: "缺少 environments 列表") }
                knownHosts = ["local"] + environments.map { text($0["name"]) }.filter { !$0.isEmpty && $0 != "local" }
                discoveryError = nil
            } catch { discoveryError = "环境发现失败：" + error.localizedDescription }
            do {
                let r = try cli.call(["bot", "list"])
                cachedBots = try SnapshotParser.bots(r); botsAt = Date(); rosterError = nil
                let unreachable = r["unreachable"] as? [[String: Any]] ?? []
                if !unreachable.isEmpty { rosterError = "部分 Bot 名册不可达：" + unreachable.map { text($0["name"]) }.joined(separator: "、") }
            } catch { rosterError = "Bot 名册：" + error.localizedDescription }
            discoveryAt = Date()
        }
        next.bots = cachedBots; next.botsFetchedAt = botsAt; next.botError = rosterError; next.discoveryError = discoveryError
        let hosts = Array(Set(knownHosts + cachedBots.map(\.host))).sorted { a,b in a == "local" || (b != "local" && a < b) }
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 3
        let results = HostResults()
        for name in hosts {
            queue.addOperation { [self] in
                var snapshot = previous.host(name) ?? HostSnapshot(name: name, workspaces: [], fetchedAt: nil, error: nil, truncated: false)
                do {
                    let r = try cli.call(["worktree", "ps", "--limit", "200"], host: name)
                    snapshot.workspaces = try SnapshotParser.workspaces(r, host: name)
                    snapshot.fetchedAt = Date(); snapshot.error = nil; snapshot.truncated = bool(r["truncated"])
                } catch { snapshot.error = error.localizedDescription }
                results.append(snapshot)
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        next.hosts = results.get().sorted { a,b in a.name == "local" || (b.name != "local" && a.name < b.name) }
        // Recent bot conversation is read independently of SOUL / specialty metadata.
        for index in next.bots.indices {
            let bot = next.bots[index]
            if let previousBot = previous.bots.first(where: { $0.id == bot.id }) {
                next.bots[index].conversation = previousBot.conversation
            }
            guard next.host(bot.host)?.reachable == true else { continue }
            do {
                let r = try cli.call(["bot","chats","--bot",bot.name],host: bot.host)
                next.bots[index].conversation = try SnapshotParser.latestChat(r)
                next.bots[index].conversationError = nil
            } catch { next.bots[index].conversationError = error.localizedDescription }
        }
        // Read the complete newest assistant reply for settled Bot-owned sessions.
        // Inventory snippets are heads: approval questions often appear at the end.
        // Cache by current session activity and prompt/reply head; retry failures.
        func checkReply(_ agent:inout AgentRow,host:String) {
            if agent.activity == .done {
                let key = host + ":" + agent.id
                let signature = String(agent.updatedAt?.timeIntervalSince1970 ?? 0) + agent.task + agent.reply
                let cached = replyChecks[key]
                let reusable = cached?.signature == signature && Date().timeIntervalSince(cached!.checkedAt) < (cached?.error == false ? 60 : 30)
                if !reusable {
                    do {
                        let r = try cli.call(["agent","read","orca_session_id:"+agent.id,"--limit","100"],host:host)
                        replyChecks[key] = (signature,ReplyNeedDetector.currentReply(r),Date(),false)
                    } catch { replyChecks[key] = (signature,nil,Date(),true) }
                }
                if let entry = replyChecks[key] {
                    agent.replyCheckError = entry.error ? "完整回复核对失败" : nil
                    if let reply = entry.reply {
                        agent.replyNeeded = ReplyNeedDetector.needsReply(reply)
                        if agent.replyNeeded { agent.reply = reply; agent.fullReply = true }
                    }
                }
            }
            for i in agent.children.indices { checkReply(&agent.children[i],host:host) }
        }
        for hi in next.hosts.indices where next.hosts[hi].reachable {
            let hostName = next.hosts[hi].name
            for wi in next.hosts[hi].workspaces.indices where next.hosts[hi].workspaces[wi].bot != nil {
                for ai in next.hosts[hi].workspaces[wi].agents.indices {
                    checkReply(&next.hosts[hi].workspaces[wi].agents[ai],host:hostName)
                }
            }
        }
        next.completedAt = Date(); return next
    }
}
private final class HostResults {
    private let lock = NSLock(); private var values: [HostSnapshot] = []
    func append(_ s: HostSnapshot) { lock.lock(); values.append(s); lock.unlock() }
    func get() -> [HostSnapshot] { lock.lock(); defer { lock.unlock() }; return values }
}
