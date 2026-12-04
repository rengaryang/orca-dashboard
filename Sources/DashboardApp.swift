import AppKit
import SwiftUI

private let accent = Color(red: 0.38,green: 0.90,blue: 0.76)
private let muted = Color.white.opacity(0.48)
private func stateColor(_ state: Activity) -> Color {
    switch state { case .working: return accent; case .attention: return .orange; case .error: return .red; case .done: return .blue; default: return muted }
}
private func ago(_ date: Date?) -> String {
    guard let date else { return "未同步" }
    let seconds = max(0,Int(Date().timeIntervalSince(date)))
    if seconds < 60 { return "刚刚" }; if seconds < 3600 { return "\(seconds / 60) 分钟前" }; if seconds < 86400 { return "\(seconds / 3600) 小时前" }; return "\(seconds / 86400) 天前"
}

enum ResultRetention: Int, CaseIterable {
    case disabled = 0, thirtyMinutes = 30, oneHour = 60, oneDay = 1440
    var title: String {
        switch self { case .disabled: return "关闭"; case .thirtyMinutes: return "30 分钟"; case .oneHour: return "1 小时"; case .oneDay: return "24 小时" }
    }
}
final class DashboardModel: ObservableObject {
    @Published var snapshot = DashboardSnapshot()
    @Published var refreshing = false
    @Published var paused = false
    @Published var pinned = true
    @Published var expanded = false
    @Published var showAll = false
    @Published var tab = 0
    @Published var notices: [CompletionNotice] = []
    @Published var interval: Double = 5
    @Published var selecting = false
    @Published var analytics = AnalyticsSnapshot()
    @Published var statsLoading = false
    @Published var statsRange = "7d"
    @Published var interactions: [InteractionSession] = []
    @Published var interactionLoading = false
    @Published var activeInteractionID: String?
    @Published var interactionSending = Set<String>()
    @Published var interactionMessages: [String:String] = [:]
    @Published var pendingInteractions: [String:PendingInteraction] = [:]
    private let interactionBridge = InteractionBridge()
    private let interactionQueue = DispatchQueue(label:"orca.dashboard.interaction",qos:.utility)
    var onAttention: (() -> Void)?
    var onInteractionEditing: ((Bool) -> Void)?
    private var knownAttention = Set<String>()
    private var explicitlyOpenedTarget: InteractionTarget?
    var editingInteraction: Bool { activeInteractionID != nil }
    func openInteraction(_ id: String? = nil) {
        expanded = true; tab = 4; activeInteractionID = id
        onInteractionEditing?(editingInteraction); onWindowChange?()
        refreshInteractions()
    }
    func openConversation(_ target:InteractionTarget) {
        if let item = snapshot.needsYou.first(where: { $0.host == target.host && $0.chatId == target.sessionId }) {
            explicitlyOpenedTarget = nil; openInteraction(item.id); return
        }
        explicitlyOpenedTarget = target; openInteraction(target.id)
    }
    func closeInteractionEditor() {
        activeInteractionID = nil; onInteractionEditing?(false)
    }
    func refreshInteractions() {
        guard !interactionLoading else { return }
        if let target = explicitlyOpenedTarget,snapshot.needsYou.contains(where: { $0.host == target.host && $0.chatId == target.sessionId }) { explicitlyOpenedTarget = nil }
        var targets = InteractionRules.targets(snapshot)
        if let target = explicitlyOpenedTarget,snapshot.host(target.host)?.reachable == true,!targets.contains(where: { $0.id == target.id }) { targets.append(target) }
        let targetIDs = Set(targets.map(\.id)).union(snapshot.needsYou.map(\.id))
        if let activeInteractionID,!targetIDs.contains(activeInteractionID) { closeInteractionEditor() }
        interactions.removeAll { !targetIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        interactionLoading = true
        interactionQueue.async { [weak self] in
            guard let self else { return }
            let sessions = targets.map { target -> InteractionSession in
                do { return try self.interactionBridge.read(target) }
                catch { return InteractionSession(target:target,error:"无法读取可操作请求，请在 Orca 中处理") }
            }
            DispatchQueue.main.async {
                var liveIDs = Set(InteractionRules.targets(self.snapshot).map(\.id))
                if let target = self.explicitlyOpenedTarget,self.snapshot.host(target.host)?.reachable == true { liveIDs.insert(target.id) }
                self.interactions = sessions.filter { liveIDs.contains($0.id) }; self.interactionLoading = false
            }
        }
    }
    func submitInteraction(session: InteractionSession,prompt: InteractivePrompt? = nil,optionId: String? = nil,answers: [QuestionAnswer]? = nil,text: String? = nil) {
        let key = prompt.map { session.id + ":" + $0.id } ?? session.id + ":message:" + session.waitingKey
        guard !interactionLoading, !interactionSending.contains(key),pendingInteractions[key] == nil,
              snapshot.host(session.target.host)?.reachable == true,session.supported,
              !snapshot.needsYou.contains(where: { $0.host == session.target.host && $0.chatId == session.target.sessionId }) else { return }
        if let prompt {
            guard session.requests.contains(where: { $0.id == prompt.id }),prompt.body.personOnly != true else { return }
            if prompt.body.kind == "approval" { guard prompt.body.options.contains(where: { $0.id == optionId }) else { return } }
            else { guard let answers,InteractionRules.valid(prompt.body.formQuestions,answers:answers) else { return } }
        } else { guard session.canSend,let text,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,text.utf8.count <= 65536 else { return } }
        let payload = InteractionBridge.payload(session:session,prompt:prompt,optionId:optionId,answers:answers,text:text)
        pendingInteractions[key] = PendingInteraction(payload:payload)
        performInteraction(key:key,payload:payload)
    }
    func retryInteraction(_ key: String) {
        guard let pending = pendingInteractions[key],!pending.accepted,!interactionSending.contains(key) else { return }
        var payload = pending.payload; payload["retry"] = true
        performInteraction(key:key,payload:payload)
    }
    private func performInteraction(key: String,payload: [String:Any]) {
        interactionSending.insert(key); interactionMessages[key] = "正在提交…"
        interactionQueue.async { [weak self] in
            guard let self else { return }
            var accepted = false; var message = "回执不确定。请核对原提交，或在 Orca 中处理；不要新建重复提交。"
            do {
                let result = try self.interactionBridge.call(payload)
                accepted = result["accepted"] as? Bool == true
                if accepted { message = result["status"] as? String == "queued" ? "已由 Orca 接收并排队，不代表已完成" : "Orca 已确认接收" }
            } catch { /* Preserve payload and operation id for explicit receipt replay. */ }
            DispatchQueue.main.async {
                self.interactionSending.remove(key); self.interactionMessages[key] = message
                if accepted {
                    self.pendingInteractions[key]?.accepted = true
                    self.closeInteractionEditor(); self.refresh(force:true)
                }
                self.refreshInteractions()
            }
        }
    }
    private let statsLoader = AnalyticsLoader()
    private let statsQueue = DispatchQueue(label:"orca.dashboard.stats",qos:.utility)
    func refreshStats(force: Bool = false) {
        guard !statsLoading else { return }
        if !force, analytics.range == statsRange, let at = analytics.fetchedAt, Date().timeIntervalSince(at) < 60 { return }
        guard !snapshot.hosts.isEmpty else { return }
        statsLoading = true
        let current = snapshot; let range = statsRange
        statsQueue.async { [weak self] in
            guard let self else { return }; let result = self.statsLoader.load(snapshot:current,range:range)
            DispatchQueue.main.async { self.analytics = result; self.statsLoading = false }
        }
    }
    @Published var selectedResults = Set<String>()
    @Published var retention: ResultRetention
    @Published var handleSize: HandleSize
    func setHandleSize(_ size: HandleSize) {
        handleSize = size; settings.set(size.rawValue,forKey:"edgeHandleSize")
        onWindowChange?()
    }
    private let settings: UserDefaults
    private var cleanupTimer: Timer?
    init(settings: UserDefaults = .standard) {
        self.settings = settings
        retention = ResultRetention(rawValue: settings.integer(forKey:"resultRetentionMinutes")) ?? .disabled
        handleSize = HandleSize(rawValue:settings.string(forKey:"edgeHandleSize") ?? "") ?? .standard
    }
    var onWindowChange: (() -> Void)?
    var onCompletion: (() -> Void)?
    private let loader = SnapshotLoader()
    private let tracker = CompletionTracker()
    private let queue = DispatchQueue(label: "orca.dashboard.refresh",qos: .utility)
    private var timer: Timer?
    func start() {
        resetTimer(); resetCleanupTimer(); refresh(force:true)
    }
    private func resetCleanupTimer() {
        cleanupTimer?.invalidate()
        guard retention != .disabled else { cleanupTimer = nil; return }
        cleanupTimer = Timer.scheduledTimer(withTimeInterval:30,repeats:true) { [weak self] _ in self?.cleanupExpired() }
        if let cleanupTimer { RunLoop.main.add(cleanupTimer,forMode:.common) }
    }
    func setRetention(_ policy: ResultRetention) {
        retention = policy
        settings.set(policy.rawValue,forKey:"resultRetentionMinutes")
        resetCleanupTimer(); cleanupExpired()
    }
    @discardableResult func cleanupExpired(now: Date = Date()) -> Int {
        guard retention != .disabled else { return 0 }
        let expired = Set(notices.filter { now.timeIntervalSince($0.receivedAt) >= Double(retention.rawValue) * 60 }.map(\.id))
        return removeResults(expired)
    }
    func resetTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval,repeats:true) { [weak self] _ in guard let self,!self.paused else { return }; self.refresh() }
        if let timer { RunLoop.main.add(timer,forMode: .common) }
    }
    func refresh(force: Bool = false) {
        guard !refreshing else { return }; refreshing = true
        let previous = snapshot
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.loader.load(previous:previous,forceDiscovery:force)
            var finished = self.tracker.observe(result)
            for i in finished.indices {
                do {
                    let r = try self.loader.cli.call(["agent","read","orca_session_id:" + finished[i].conversation.sessionId,"--limit","100"],host:finished[i].host)
                    finished[i].conversation = try SnapshotParser.fullConversation(r,fallback:finished[i].conversation)
                } catch { finished[i].readError = error.localizedDescription }
            }
            DispatchQueue.main.async { self.apply(result,finished:finished) }
        }
    }
    func apply(_ result: DashboardSnapshot,finished: [CompletionNotice]) {
        snapshot = result; refreshing = false
        let attention = Set(InteractionRules.targets(result).map(\.id) + result.needsYou.map(\.changeKey))
        let appeared = attention.subtracting(knownAttention); knownAttention = attention
        if !appeared.isEmpty && !editingInteraction {
            expanded = true; tab = 4; onWindowChange?(); onAttention?()
        }
        if !InteractionRules.targets(result).isEmpty || !interactions.isEmpty { refreshInteractions() }
        if !finished.isEmpty {
            notices.insert(contentsOf:finished,at:0); notices = Array(notices.prefix(20))
            selectedResults.formIntersection(Set(notices.map(\.id)))
            cleanupExpired()
            if !editingInteraction && InteractionRules.targets(result).isEmpty && result.needsYou.isEmpty { expanded = true; tab = 2 }
            onWindowChange?(); if !editingInteraction && InteractionRules.targets(result).isEmpty && result.needsYou.isEmpty { onCompletion?() }
        } else { onWindowChange?() }
        if tab == 3 && expanded { refreshStats() }
    }
    func shutdown() { timer?.invalidate(); cleanupTimer?.invalidate(); loader.cli.cancelAll() }
    var ongoingBots: [BotRow] {
        snapshot.bots.filter { let a = snapshot.botActivity($0); return a == .working || a == .attention }
            .sorted { snapshot.botActivity($0).rank < snapshot.botActivity($1).rank }
    }
    var visibleBots: [BotRow] { showAll ? snapshot.bots : ongoingBots }
    var workspaces: [WorkspaceRow] {
        let rows = showAll ? snapshot.workspaces : snapshot.workspaces.filter { w in w.activity == .working || w.activity == .attention || snapshot.needsYou.contains(where: { item in item.host == w.host && w.allAgents.contains(where: { $0.id == item.chatId }) }) }
        return rows.sorted { $0.activity.rank < $1.activity.rank }
    }
    var width: CGFloat { expanded && (tab == 3 || tab == 4) ? 440 : 320 }
    var height: CGFloat {
        if expanded { return tab == 3 || tab == 4 ? 600 : 440 }
        return ongoingBots.isEmpty ? 56 : CGFloat(min(340,56 + ongoingBots.count * 108))
    }
    func openAll() { showAll = true; expanded = true; tab = 0; onWindowChange?() }
    func collapse() { closeInteractionEditor(); expanded = false; showAll = false; cancelSelection(); onWindowChange?() }
    func cancelSelection() { selecting = false; selectedResults.removeAll() }
    func toggleSelection(_ id: String) {
        guard notices.contains(where: { $0.id == id }) else { return }
        if selectedResults.contains(id) { selectedResults.remove(id) } else { selectedResults.insert(id) }
    }
    func selectAllResults() {
        let ids = Set(notices.map(\.id))
        if selectedResults == ids { selectedResults.removeAll() } else { selectedResults = ids }
    }
    @discardableResult func removeResults(_ ids: Set<String>) -> Int {
        guard !ids.isEmpty else { return 0 }
        let before = notices.count
        notices.removeAll { ids.contains($0.id) }
        selectedResults.formIntersection(Set(notices.map(\.id)))
        let removed = before - notices.count
        if removed > 0 && notices.isEmpty {
            cancelSelection()
            if tab == 2 { collapse() }
        }
        return removed
    }
    func clearSelected() { removeResults(selectedResults); cancelSelection() }
    func clearAll() { removeResults(Set(notices.map(\.id))); cancelSelection() }
    func dismiss(_ id: String) { removeResults([id]) }
}

struct DragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ view: NSView,context: Context) {}
    final class Handle: NSView {
        private var origin: NSPoint?; private var pointer: NSPoint?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            origin = window?.frame.origin; pointer = NSEvent.mouseLocation
            NotificationCenter.default.post(name:Notification.Name("OrcaDashboardDragBegin"),object:window)
        }
        override func mouseDragged(with event: NSEvent) { guard let origin,let pointer else { return }; let now = NSEvent.mouseLocation; window?.setFrameOrigin(NSPoint(x:origin.x + now.x - pointer.x,y:origin.y + now.y - pointer.y)) }
        override func mouseUp(with event: NSEvent) {
            origin = nil; pointer = nil
            NotificationCenter.default.post(name:Notification.Name("OrcaDashboardDragEnd"),object:window)
        }
    }
}
struct SmallButton: View {
    let icon: String; let label: String; let action: () -> Void
    var body: some View { Button(action:action) { Image(systemName:icon).font(.system(size:11)).foregroundStyle(muted).frame(width:23,height:26) }.buttonStyle(.plain).help(label).accessibilityLabel(label) }
}
func safeConversationText(_ text: String) -> String {
    let keyPattern = #"(?i)(?:sk-[a-z0-9_-]{8,}|(?:api[_ -]?key|token|secret|password)\s*[:=]\s*[^\s，。；]+)"#
    guard let regex = try? NSRegularExpression(pattern:keyPattern) else { return text }
    return regex.stringByReplacingMatches(in:text,range:NSRange(text.startIndex...,in:text),withTemplate:"[已隐藏敏感凭据]")
}
struct ConversationView: View {
    let conversation: ConversationSummary?
    var detailed = false
    var completed = false
    var body: some View {
        if let c = conversation {
            VStack(alignment:.leading,spacing:5) {
                if !c.asked.isEmpty {
                    HStack(alignment:.top,spacing:5) { Text("问").foregroundStyle(muted); Text(c.asked.hasPrefix("You are responding in the shared group") ? "群聊：\(c.title)（本次输入摘要不可用）" : safeConversationText(c.asked)).foregroundStyle(Color.white.opacity(0.76)).lineLimit(detailed ? 4 : 1) }.font(.system(size:11))
                }
                if !c.said.isEmpty {
                    HStack(alignment:.top,spacing:5) { Text(completed ? "结果" : "答").foregroundStyle(completed ? accent : muted); Text(safeConversationText(c.said)).foregroundStyle(Color.white.opacity(0.68)).lineLimit(detailed ? nil : 2).textSelection(.enabled) }.font(.system(size:11))
                } else { Text(completed ? "本次结果尚未同步，等待后续刷新" : "暂无最近回复").font(.system(size:10)).foregroundStyle(muted) }
                if detailed && !c.fullReply { Text("对话摘要 · 原文可能被 Orca 截断").font(.system(size:9)).foregroundStyle(muted) }
            }
        } else { Text("暂无最近对话").font(.system(size:11)).foregroundStyle(muted) }
    }
}
struct BotCard: View {
    let bot: BotRow; let snapshot: DashboardSnapshot
    var respond: (() -> Void)? = nil
    var replyToConversation: (() -> Void)? = nil
    @State private var detailed = false
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            Button { detailed.toggle() } label: {
                HStack(spacing:6) {
                    Circle().fill(stateColor(snapshot.botActivity(bot))).frame(width:5,height:5)
                    Text(bot.name).font(.system(size:12,weight:.semibold)).foregroundStyle(.white)
                    Spacer(); Text(snapshot.needsYou.contains(where: { $0.botId == bot.id }) ? "需要你" : snapshot.botActivity(bot).title).font(.system(size:10)).foregroundStyle(stateColor(snapshot.botActivity(bot)))
                    Image(systemName:detailed ? "chevron.up" : "chevron.down").font(.system(size:8)).foregroundStyle(muted)
                }
            }.buttonStyle(.plain).accessibilityLabel("Bot \(bot.name) 最近对话")
            ConversationView(conversation:snapshot.conversation(for:bot),detailed:detailed)
            if snapshot.botActivity(bot) == .attention,let respond {
                Button("确认 / 回复") { respond() }.buttonStyle(.plain).font(.system(size:11,weight:.semibold)).foregroundStyle(.orange)
            }
            if detailed {
                if let replyToConversation,snapshot.host(bot.host)?.reachable == true,snapshot.conversation(for:bot) != nil {
                    Button("回复此会话") { replyToConversation() }.buttonStyle(.plain).font(.system(size:11)).foregroundStyle(accent)
                }
                Text(bot.host + " · " + ago(snapshot.conversation(for:bot)?.updatedAt)).font(.system(size:9)).foregroundStyle(muted)
                if let error = bot.conversationError { Text("对话同步失败：" + error).font(.system(size:9)).foregroundStyle(.orange) }
                if snapshot.host(bot.host)?.reachable != true { Text("离线快照 · 非实时状态").font(.system(size:9)).foregroundStyle(.orange) }
            }
        }.padding(10).background(Color.white.opacity(0.04),in:RoundedRectangle(cornerRadius:9))
    }
}
struct WorkspaceCard: View {
    let workspace: WorkspaceRow; let stale: Bool
    var respond: (() -> Void)? = nil
    @State private var detailed = false
    var conversation: ConversationSummary? { workspace.latestAgent.map { ConversationSummary(sessionId:$0.id,title:$0.name,asked:$0.task,said:$0.reply,updatedAt:$0.updatedAt,fullReply:$0.fullReply) } }
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            Button { detailed.toggle() } label: {
                HStack { Text(workspace.name).font(.system(size:12,weight:.semibold)).lineLimit(1); Spacer(); Text(stale ? "快照" : workspace.activity.title).font(.system(size:10)).foregroundStyle(stale ? .orange : stateColor(workspace.activity)) }
            }.buttonStyle(.plain).accessibilityLabel("工作区 \(workspace.name) 最近对话")
            ConversationView(conversation:conversation,detailed:detailed)
            if !stale,workspace.activity == .attention,let respond {
                Button("确认 / 回复") { respond() }.buttonStyle(.plain).font(.system(size:11)).foregroundStyle(.orange)
            }
            Text(workspace.host + " · " + ago(conversation?.updatedAt)).font(.system(size:9)).foregroundStyle(muted)
        }.padding(10).background(Color.white.opacity(0.04),in:RoundedRectangle(cornerRadius:9))
    }
}
struct CompletionCard: View {
    let notice: CompletionNotice; let dismiss: () -> Void
    var reply: (() -> Void)? = nil
    var selecting = false
    var selected = false
    var toggle: () -> Void = {}
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:6) {
                if selecting {
                    Button(action:toggle) { Image(systemName:selected ? "checkmark.square.fill" : "square").foregroundStyle(selected ? accent : muted) }
                        .buttonStyle(.plain).accessibilityLabel((selected ? "取消选择结果 " : "选择结果 ") + notice.botName)
                }
                Image(systemName:notice.failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill").foregroundStyle(notice.failed ? .orange : accent)
                Text(notice.botName).font(.system(size:12,weight:.semibold)); Spacer()
                if !selecting { SmallButton(icon:"checkmark",label:"已读并收起结果",action:dismiss) }
            }
            Text((notice.failed ? "执行结束 · 有异常" : "执行完成") + " · " + notice.workspace).font(.system(size:10)).foregroundStyle(muted)
            ConversationView(conversation:notice.conversation,detailed:true,completed:true)
            if let reply { Button("回复此会话") { reply() }.buttonStyle(.plain).font(.system(size:11)).foregroundStyle(accent) }
            if let error = notice.readError { Text("完整回复读取失败，当前为摘要：" + error).font(.system(size:9)).foregroundStyle(.orange) }
            Text(notice.host + " · " + ago(notice.receivedAt)).font(.system(size:9)).foregroundStyle(muted)
        }.padding(11).background(accent.opacity(0.055),in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).stroke(accent.opacity(0.18)))
    }
}
struct DashboardView: View {
    @ObservedObject var model: DashboardModel
    let hide: () -> Void
    var body: some View {
        VStack(spacing:0) {
            header
            if model.expanded {
                HStack(spacing:12) {
                    tab("Bots",0); tab("工作区",1); tab("结果 \(model.notices.count)",2); tab("统计",3); tab("待处理",4)
                    Spacer()
                    if model.tab < 2 { Button(model.showAll ? "全部" : "进行中") { model.showAll.toggle() }.buttonStyle(.plain).font(.system(size:10)).foregroundStyle(accent).accessibilityLabel("切换全部或进行中") }
                }.padding(.horizontal,12).padding(.bottom,8)
                Divider().opacity(0.2)
                if model.tab == 2 { resultToolbar }
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:7) {
                        if model.tab == 4 { InteractionView(model:model) }
                        else if model.tab == 3 { StatsView(model:model) }
                        else if model.tab == 2 {
                            if model.notices.isEmpty { empty("暂无新的完成结果") }
                            ForEach(model.notices) { notice in
                                CompletionCard(notice:notice,dismiss:{ model.dismiss(notice.id) },reply:{ model.openConversation(InteractionTarget(host:notice.host,sessionId:notice.conversation.sessionId,name:notice.botName,workspace:notice.workspace)) },selecting:model.selecting,
                                    selected:model.selectedResults.contains(notice.id),toggle:{ model.toggleSelection(notice.id) })
                            }
                        } else if model.tab == 0 {
                            if model.visibleBots.isEmpty { empty("暂无进行中的 Bot") }
                            ForEach(model.visibleBots) { bot in BotCard(bot:bot,snapshot:model.snapshot,respond:{
                                let target = InteractionRules.targets(model.snapshot).first { $0.host == bot.host && $0.name == bot.name }
                                model.openInteraction(target?.id)
                            },replyToConversation:{
                                if let c = model.snapshot.conversation(for:bot) { model.openConversation(InteractionTarget(host:bot.host,sessionId:c.sessionId,name:bot.name,workspace:c.title)) }
                            }) }
                        } else {
                            if model.workspaces.isEmpty { empty("暂无进行中的工作区") }
                            ForEach(model.workspaces) { w in WorkspaceCard(workspace:w,stale:model.snapshot.host(w.host)?.reachable != true,respond:{ model.openInteraction() }) }
                        }
                        if let e = model.snapshot.runtimeError { Text("Runtime 未连接 · " + e).font(.system(size:10)).foregroundStyle(.orange) }
                        ForEach(model.snapshot.hosts.filter { !$0.reachable }) { h in Text(h.name + " 离线 · 保留快照").font(.system(size:9)).foregroundStyle(.orange) }
                    }.padding(10)
                }
                footer
            } else if !model.ongoingBots.isEmpty {
                ScrollView { LazyVStack(spacing:6) { ForEach(model.ongoingBots) { b in BotCard(bot:b,snapshot:model.snapshot,respond:{ model.openInteraction() }) } }.padding(.horizontal,9).padding(.bottom,8) }
            }
        }.background(Color(red:0.055,green:0.066,blue:0.085).opacity(0.97))
            .clipShape(RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).stroke(Color.white.opacity(0.13)))
            .preferredColorScheme(.dark)
            .onChange(of:model.pinned) { _ in model.onWindowChange?() }
            .onChange(of:model.expanded) { _ in model.onWindowChange?() }
            .onChange(of:model.interval) { _ in model.resetTimer() }
    }
    private var resultToolbar: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:10) {
                Button(model.selecting ? "取消" : "选择清理") {
                    if model.selecting { model.cancelSelection() } else { model.selecting = true }
                }.disabled(model.notices.isEmpty && !model.selecting)
                if model.selecting {
                    Button(model.selectedResults.count == model.notices.count ? "取消全选" : "全选") { model.selectAllResults() }
                    Button("清理所选 \(model.selectedResults.count)") { model.clearSelected() }.disabled(model.selectedResults.isEmpty)
                } else {
                    Button("一键清空") { model.clearAll() }.disabled(model.notices.isEmpty)
                }
                Spacer()
            }.font(.system(size:10)).buttonStyle(.plain).foregroundStyle(accent)
            HStack {
                Text("仅清理仪表盘结果").font(.system(size:9)).foregroundStyle(muted)
                Spacer()
                Menu {
                    ForEach(ResultRetention.allCases,id:\.rawValue) { policy in
                        Button(policy == .disabled ? "关闭自动清理" : "结果保留 \(policy.title) 后清理") { model.setRetention(policy) }
                    }
                } label: {
                    Text(model.retention == .disabled ? "定时清理：关" : "保留 " + model.retention.title)
                }.menuStyle(.borderlessButton).fixedSize().font(.system(size:10)).foregroundStyle(accent).accessibilityLabel("定时清理设置")
            }
        }.padding(.horizontal,11).padding(.vertical,7)
    }
    private var header: some View {
        HStack(spacing:7) {
            Image(systemName:"circle.hexagongrid.fill").font(.system(size:17)).foregroundStyle(accent)
            VStack(alignment:.leading,spacing:3) {
                Text("ORCA 1.7.3").font(.system(size:11,weight:.bold,design:.rounded)).tracking(1.7)
                Text(summary).font(.system(size:9)).foregroundStyle(muted).lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading).overlay(DragHandle())
            Menu {
                Button("查看所有 Bot 和工作区") { model.openAll() }
                Button(model.pinned ? "取消置顶" : "置顶") { model.pinned.toggle() }
                Menu("把手大小：" + model.handleSize.title) {
                    ForEach(HandleSize.allCases,id:\.rawValue) { size in
                        Button(size.menuTitle + (model.handleSize == size ? " ✓" : "")) { model.setHandleSize(size) }
                    }
                }
                Button("立即刷新") { model.refresh(force:true) }
                ForEach([5.0,10.0,30.0],id:\.self) { n in Button("每 \(Int(n)) 秒刷新") { model.interval = n } }
                Button(model.paused ? "恢复自动刷新" : "暂停自动刷新") { model.paused.toggle() }
                Divider(); Button("退出 Orca Dashboard") { NSApp.terminate(nil) }
            } label: { Image(systemName:"ellipsis").font(.system(size:12)).foregroundStyle(muted) }.menuStyle(.borderlessButton).frame(width:20).accessibilityLabel("仪表盘菜单")
            SmallButton(icon:model.expanded ? "chevron.up" : "chevron.down",label:model.expanded ? "收起仪表盘" : "展开仪表盘") { if model.expanded { model.collapse() } else { model.expanded = true; model.onWindowChange?() } }
            SmallButton(icon:"xmark",label:"隐藏到菜单栏",action:hide)
        }.padding(.horizontal,11).frame(height:56)
    }
    private var summary: String {
        if model.paused { return "刷新已暂停" }
        if model.snapshot.runtimeError != nil { return "Runtime 未连接" }
        if model.snapshot.completedAt == nil { return "正在连接…" }
        let offline = model.snapshot.hosts.filter { !$0.reachable }.count
        if offline > 0 { return "\(model.ongoingBots.count) 个进行中 · \(offline) 个环境离线" }
        let awaiting = model.snapshot.needsYou.count + InteractionRules.targets(model.snapshot).count
        if awaiting > 0 { return "\(awaiting) 项需要你" }
        if !model.notices.isEmpty { return "\(model.ongoingBots.count) 个进行中 · \(model.notices.count) 个新结果" }
        return model.ongoingBots.isEmpty ? "暂无进行中的 Bot" : "\(model.ongoingBots.count) 个 Bot 进行中"
    }
    private func tab(_ title:String,_ i:Int) -> some View { Button(title) { if i != 4 { model.closeInteractionEditor() }; model.tab = i; if i != 2 { model.cancelSelection() }; model.onWindowChange?(); if i == 3 { model.refreshStats() }; if i == 4 { model.refreshInteractions() } }.buttonStyle(.plain).font(.system(size:11,weight:model.tab == i ? .semibold : .regular)).foregroundStyle(model.tab == i ? accent : muted) }
    private func empty(_ text:String) -> some View { Text(text).font(.system(size:11)).foregroundStyle(muted).frame(maxWidth:.infinity).padding(.vertical,18) }
    private var footer: some View {
        HStack { Text(model.refreshing ? "同步中…" : "同步 " + ago(model.snapshot.completedAt)).font(.system(size:9)).foregroundStyle(muted); Spacer(); Text("手动交互").font(.system(size:9)).foregroundStyle(muted); SmallButton(icon:"arrow.clockwise",label:"立即刷新") { model.refresh(force:true) } }.padding(.horizontal,11).frame(height:30)
    }
}
final class HoverHostingView: NSHostingView<DashboardView> {
    var hoverChanged: ((Bool) -> Void)?
    private var hoverArea: NSTrackingArea?
    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        super.updateTrackingAreas()
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(area); hoverArea = area
    }
    override func mouseEntered(with event:NSEvent) { hoverChanged?(true) }
    override func mouseExited(with event:NSEvent) { hoverChanged?(false) }
}
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
final class EdgeHandleView: NSView {
    var reveal: (() -> Void)?
    var sizeSelected: ((HandleSize) -> Void)?
    var currentSize: HandleSize = .standard
    var horizontal = false { didSet { needsDisplay = true } }
    private(set) var activity: HandleActivity = .unknown
    private var animationTimer: Timer?
    private var shown = false
    private var phase: Double = 0
    func setActivity(_ value: HandleActivity,visible: Bool) {
        activity = value; shown = visible
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animate = visible && value.isAnimated && !reduce
        if animate && animationTimer == nil {
            animationTimer = Timer.scheduledTimer(withTimeInterval:1.0/24,repeats:true) { [weak self] _ in
                guard let self else { return }; self.phase += 1.0/24; self.needsDisplay = true
            }
            if let animationTimer { RunLoop.main.add(animationTimer,forMode:.common) }
        } else if !animate { stopAnimation() }
        toolTip = value.caption + " · 点击唤回仪表盘"
        setAccessibilityLabel("唤回 Orca 仪表盘 · " + value.caption)
        needsDisplay = true
    }
    var isAnimating: Bool { animationTimer != nil }
    func stopAnimation() { animationTimer?.invalidate(); animationTimer = nil; phase = 0 }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with:event) } else { reveal?() }
    }
    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu(title:"把手大小")
        for (index,size) in HandleSize.allCases.enumerated() {
            let item = NSMenuItem(title:size.menuTitle,action:#selector(selectSize(_:)),keyEquivalent:"")
            item.target = self; item.tag = index; item.state = currentSize == size ? .on : .off; menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu,with:event,for:self)
    }
    @objc private func selectSize(_ item: NSMenuItem) {
        guard HandleSize.allCases.indices.contains(item.tag) else { return }
        sizeSelected?(HandleSize.allCases[item.tag])
    }
    override func draw(_ dirtyRect: NSRect) {
        let base: NSColor
        switch activity {
        case .running: base = NSColor(calibratedRed:0.38,green:0.90,blue:0.76,alpha:1)
        case .waiting: base = NSColor(calibratedRed:1,green:0.65,blue:0.25,alpha:1)
        case .idle: base = NSColor(calibratedRed:0.34,green:0.60,blue:0.54,alpha:1)
        case .unknown: base = NSColor(calibratedWhite:0.5,alpha:1)
        }
        let pulse = animationTimer == nil ? 0.5 : 0.5 + 0.5*sin(phase * .pi * (activity == .waiting ? 0.9 : 1.3))
        NSColor(calibratedRed:0.055,green:0.085,blue:0.085,alpha:0.98).setFill()
        NSBezierPath(roundedRect:bounds,xRadius:6,yRadius:6).fill()
        base.withAlphaComponent(activity.isAnimated ? 0.18 + pulse*0.25 : 0.13).setFill()
        NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:5,yRadius:5).fill()
        let axisLength = horizontal ? bounds.width : bounds.height
        let thickness = max(2,min(4,(horizontal ? bounds.height : bounds.width)*0.25))
        let length = max(6,axisLength*(activity.isAnimated ? 0.65 : 0.43))
        let bar = horizontal ? NSRect(x:bounds.midX-length/2,y:bounds.midY-thickness/2,width:length,height:thickness) : NSRect(x:bounds.midX-thickness/2,y:bounds.midY-length/2,width:thickness,height:length)
        base.withAlphaComponent(activity.isAnimated ? 0.55 + pulse*0.45 : 0.75).setFill()
        NSBezierPath(roundedRect:bar,xRadius:1.5,yRadius:1.5).fill()
        if activity == .running && animationTimer != nil {
            let progress = CGFloat((phase / 1.6).truncatingRemainder(dividingBy:1))
            let spot = horizontal ? NSRect(x:bar.minX + (bar.width-9)*progress,y:bar.minY-0.5,width:9,height:4) : NSRect(x:bar.minX-0.5,y:bar.minY + (bar.height-9)*progress,width:4,height:9)
            let glow = NSShadow(); glow.shadowColor = base.withAlphaComponent(0.8); glow.shadowBlurRadius = 4
            NSGraphicsContext.saveGraphicsState(); glow.set()
            NSColor.white.withAlphaComponent(0.92).setFill(); NSBezierPath(roundedRect:spot,xRadius:2,yRadius:2).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
    deinit { animationTimer?.invalidate() }
}
final class AppDelegate: NSObject,NSApplicationDelegate,NSWindowDelegate {
    let model = DashboardModel()
    private var panel: FloatingPanel!
    private var statusItem: NSStatusItem!
    private var handlePanel: FloatingPanel!
    private var edgeState = EdgeDockState()
    private var edgeScreenID: UInt32?
    private var dragInProgress = false
    private var positioning = false
    private var popupTimer: Timer?
    func applicationDidFinishLaunching(_ notification:Notification) {
        NSApp.setActivationPolicy(.accessory)
        panel = FloatingPanel(contentRect:NSRect(x:0,y:0,width:320,height:56),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title = "Orca Dashboard"; panel.delegate = self; panel.isReleasedWhenClosed = false
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true; panel.hidesOnDeactivate = false
        panel.level = .floating; panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary]
        let hosting = HoverHostingView(rootView:DashboardView(model:model,hide:{ [weak self] in self?.hideWindow(showHandle:true) }))
        hosting.hoverChanged = { [weak self] _ in self?.syncAutoHideProtection() }
        panel.contentView = hosting
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1440,height:900)
        var origin = NSPoint(x:screen.maxX - 336,y:screen.maxY - 72)
        if let saved = UserDefaults.standard.string(forKey:"panelFrame") {
            let rect = NSRectFromString(saved)
            if NSScreen.screens.contains(where:{ $0.visibleFrame.intersects(rect) }) { origin = NSPoint(x:rect.minX,y:rect.maxY - 56) }
        }
        panel.setFrameOrigin(origin)
        model.onWindowChange = { [weak self] in self?.updateWindow() }
        model.onCompletion = { [weak self] in self?.revealWindow(completion:true) }
        model.onAttention = { [weak self] in self?.revealWindow(completion:true) }
        model.onInteractionEditing = { [weak self] _ in self?.syncAutoHideProtection() }
        handlePanel = FloatingPanel(contentRect:NSRect(x:0,y:0,width:12,height:56),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        handlePanel.title = "Orca 边缘把手"; handlePanel.isOpaque = false; handlePanel.backgroundColor = .clear
        handlePanel.hidesOnDeactivate = false; handlePanel.isReleasedWhenClosed = false
        handlePanel.level = .floating; handlePanel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary]
        let handle = EdgeHandleView(); handle.reveal = { [weak self] in self?.revealWindow(completion:false) }
        handle.sizeSelected = { [weak self] size in self?.model.setHandleSize(size) }
        handle.currentSize = model.handleSize
        handle.setAccessibilityElement(true); handle.setAccessibilityRole(.button); handle.setAccessibilityLabel("唤回 Orca 仪表盘")
        handlePanel.contentView = handle
        NotificationCenter.default.addObserver(self,selector:#selector(dragBegan(_:)),name:Notification.Name("OrcaDashboardDragBegin"),object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(dragEnded(_:)),name:Notification.Name("OrcaDashboardDragEnd"),object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(screenChanged),name:NSApplication.didChangeScreenParametersNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(motionChanged),name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
        statusItem = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName:"circle.hexagongrid.fill",accessibilityDescription:"Orca Dashboard")
        let menu = NSMenu()
        menu.addItem(withTitle:"显示 / 隐藏仪表盘",action:#selector(toggleWindow),keyEquivalent:"")
        menu.addItem(withTitle:"查看所有 Bot 和工作区",action:#selector(openAll),keyEquivalent:"")
        let sizeMenu = NSMenu(title:"把手大小")
        for (index,size) in HandleSize.allCases.enumerated() {
            let item = NSMenuItem(title:size.menuTitle,action:#selector(menuHandleSize(_:)),keyEquivalent:"")
            item.target = self; item.tag = index; sizeMenu.addItem(item)
        }
        let sizeItem = NSMenuItem(title:"把手大小",action:nil,keyEquivalent:""); sizeItem.submenu = sizeMenu; menu.addItem(sizeItem)
        menu.addItem(withTitle:"立即刷新",action:#selector(refresh),keyEquivalent:"")
        menu.addItem(.separator()); menu.addItem(withTitle:"退出 Orca Dashboard",action:#selector(quit),keyEquivalent:"q")
        menu.items.forEach { $0.target = self }; statusItem.menu = menu
        panel.orderFrontRegardless(); model.start()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(refresh),name:NSWorkspace.didWakeNotification,object:nil)
    }
    private func screenForAnchor() -> NSScreen? {
        if let id = edgeScreenID, let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }) { return screen }
        let frame = edgeState.anchorFrame ?? panel.frame
        return NSScreen.screens.max { a,b in
            let x = a.visibleFrame.intersection(frame),y = b.visibleFrame.intersection(frame)
            return (x.isNull ? 0 : x.width*x.height) < (y.isNull ? 0 : y.width*y.height)
        } ?? NSScreen.main
    }
    private func rememberScreen(_ screen: NSScreen) {
        edgeScreenID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
    private func saveVisibleAnchor() {
        if let frame = edgeState.anchorFrame { UserDefaults.standard.set(NSStringFromRect(frame),forKey:"panelFrame") }
    }
    private func syncHandle(visible: Bool? = nil) {
        (handlePanel?.contentView as? EdgeHandleView)?.currentSize = model.handleSize
        (handlePanel?.contentView as? EdgeHandleView)?.setActivity(HandleActivity.from(model.snapshot),visible:visible ?? (handlePanel?.isVisible == true))
    }
    func updateWindow() {
        syncHandle()
        guard !dragInProgress,let screen = screenForAnchor() else { return }
        if edgeState.hidden { if handlePanel?.isVisible == true { positionHandle(screen:screen) }; return }
        let anchor = edgeState.anchorFrame ?? panel.frame
        let height = min(model.height,screen.visibleFrame.height),width = min(model.width,screen.visibleFrame.width)
        let candidate = NSRect(x:anchor.minX,y:anchor.maxY-height,width:width,height:height)
        let rect = EdgeDockState.fitted(frame:candidate,screen:screen.visibleFrame,edge:edgeState.edge)
        positioning = true
        panel.level = model.pinned ? .floating : .normal
        panel.setFrame(rect,display:true); panel.contentView?.frame = NSRect(origin:.zero,size:rect.size)
        positioning = false; edgeState.anchorFrame = rect; rememberScreen(screen); saveVisibleAnchor()
        syncAutoHideProtection()
    }
    private func positionHandle(screen: NSScreen) {
        guard let edge = edgeState.edge else { return }
        let rect = EdgeDockState.handleFrame(anchor:edgeState.anchorFrame ?? panel.frame,screen:screen.visibleFrame,edge:edge,size:model.handleSize)
        handlePanel.setFrame(rect,display:true)
        if let view = handlePanel.contentView as? EdgeHandleView { view.horizontal = edge == .top || edge == .bottom; view.needsDisplay = true }
    }
    private func hideWindow(showHandle: Bool) {
        popupTimer?.invalidate(); popupTimer = nil
        edgeState.anchorFrame = panel.frame
        guard let screen = screenForAnchor() else { panel.orderOut(nil); return }
        rememberScreen(screen)
        if showHandle,edgeState.edge == nil { edgeState.edge = EdgeDockState.nearestEdge(frame:panel.frame,screen:screen.visibleFrame,onlyNear:false) }
        edgeState.manualHide(); panel.orderOut(nil); saveVisibleAnchor()
        if showHandle { positionHandle(screen:screen); handlePanel.orderFrontRegardless(); syncHandle(visible:true) } else { handlePanel.orderOut(nil); syncHandle(visible:false) }
    }
    private func revealWindow(completion: Bool) {
        popupTimer?.invalidate(); popupTimer = nil
        edgeState.reveal(now:Date(),completion:completion)
        handlePanel.orderOut(nil); syncHandle(visible:false); updateWindow(); panel.orderFrontRegardless() // no activate or makeKey
        syncAutoHideProtection()
    }
    private func syncAutoHideProtection() {
        guard panel != nil else { return }
        let now = Date()
        edgeState.setHover(panel.isVisible && panel.frame.contains(NSEvent.mouseLocation),now:now)
        edgeState.setInteraction(model.editingInteraction || !model.interactionSending.isEmpty,now:now)
        schedulePopupHide()
    }
    private func schedulePopupHide() {
        popupTimer?.invalidate(); popupTimer = nil
        guard let deadline = edgeState.hideAt else { return }
        popupTimer = Timer.scheduledTimer(withTimeInterval:max(0.01,deadline.timeIntervalSinceNow),repeats:false) { [weak self] _ in
            guard let self else { return }
            // Recheck actual pointer position at expiry, including windows shown
            // or resized beneath a stationary cursor and inactive panels.
            let now = Date()
            self.edgeState.setHover(self.panel.isVisible && self.panel.frame.contains(NSEvent.mouseLocation),now:now)
            self.edgeState.setInteraction(self.model.editingInteraction || !self.model.interactionSending.isEmpty,now:now)
            if self.edgeState.tick(now:now) { self.hideWindow(showHandle:true) }
            else { self.schedulePopupHide() }
        }
        if let popupTimer { RunLoop.main.add(popupTimer,forMode:.common) }
    }
    @objc private func dragBegan(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,window === panel else { return }
        dragInProgress = true; popupTimer?.invalidate(); popupTimer = nil
        edgeState.beginDrag(); handlePanel.orderOut(nil); syncHandle(visible:false)
    }
    @objc private func dragEnded(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,window === panel else { return }
        dragInProgress = false; edgeState.anchorFrame = panel.frame; edgeScreenID = nil
        guard let screen = screenForAnchor() else { return }
        rememberScreen(screen); edgeState.dragged(frame:panel.frame,screen:screen.visibleFrame)
        saveVisibleAnchor()
        if edgeState.hidden {
            if panel.frame.contains(NSEvent.mouseLocation) {
                edgeState.reveal(now:Date(),completion:false); updateWindow()
            } else { hideWindow(showHandle:true) }
        } else { updateWindow() }
    }
    @objc private func screenChanged() {
        guard let screen = screenForAnchor() else { return }; rememberScreen(screen)
        if edgeState.hidden { if handlePanel.isVisible { positionHandle(screen:screen) } } else { updateWindow() }
    }
    func windowDidMove(_ notification:Notification) {
        guard !positioning,!edgeState.hidden else { return }
        edgeState.anchorFrame = panel.frame; saveVisibleAnchor()
    }
    @objc private func menuHandleSize(_ item: NSMenuItem) {
        guard HandleSize.allCases.indices.contains(item.tag) else { return }
        model.setHandleSize(HandleSize.allCases[item.tag])
    }
    @objc private func motionChanged() { syncHandle() }
    @objc func toggleWindow() { if panel.isVisible { hideWindow(showHandle:true) } else { revealWindow(completion:false) } }
    @objc func openAll() { model.openAll(); revealWindow(completion:false) }
    @objc func refresh() {
        model.cleanupExpired(); model.refresh(force:true)
        syncAutoHideProtection()
        if edgeState.tick(now:Date()) { hideWindow(showHandle:true) }
    }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification:Notification) { popupTimer?.invalidate(); (handlePanel.contentView as? EdgeHandleView)?.stopAnimation(); model.shutdown() }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool { revealWindow(completion:false); return true }
}
@main struct DashboardMain {
    static func main() {
        if CommandLine.arguments.contains("--test-behavior") {
            let testSettings = UserDefaults(suiteName:"dev.orca.dashboard.isolated-tests")!
            testSettings.removePersistentDomain(forName:"dev.orca.dashboard.isolated-tests")
            defer { testSettings.removePersistentDomain(forName:"dev.orca.dashboard.isolated-tests") }
            let model = DashboardModel(settings:testSettings)
            var snapshot = DashboardSnapshot()
            snapshot.hosts = [HostSnapshot(name:"local",workspaces:[],fetchedAt:Date(),error:nil,truncated:false)]
            let bot = BotRow(id:"fixture",name:"fixture",provider:"test",host:"local",paused:false,chatCount:1)
            snapshot.bots = [bot]
            let conversation = ConversationSummary(sessionId:"fixture",title:"fixture",asked:"fixture question",said:"fixture result",updatedAt:Date(),fullReply:true)
            let notice = CompletionNotice(id:"fixture-event",botId:bot.id,botName:bot.name,host:"local",workspace:"fixture-workspace",conversation:conversation,failed:false,receivedAt:Date())
            var notified = false; model.onCompletion = { notified = true }
            precondition(model.handleSize == .standard)
            model.setHandleSize(.large)
            precondition(DashboardModel(settings:testSettings).handleSize == .large)
            model.setHandleSize(.standard)
            let testHandle = EdgeHandleView(frame:NSRect(x:0,y:0,width:56,height:12))
            testHandle.setActivity(.running,visible:true)
            precondition(testHandle.isAnimating == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            testHandle.setActivity(.running,visible:false); precondition(!testHandle.isAnimating)
            testHandle.setActivity(.idle,visible:true); precondition(!testHandle.isAnimating)
            testHandle.setActivity(.waiting,visible:true)
            precondition(testHandle.isAnimating == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            testHandle.stopAnimation()
            precondition(!safeConversationText("我的key为sk-example-123456789abcdef").contains("sk-example"))
            precondition(model.height == 56 && model.visibleBots.isEmpty)
            model.apply(snapshot,finished:[notice])
            precondition(model.expanded && model.tab == 2 && model.height == 440 && notified)
            precondition(model.notices.first?.conversation.said == "fixture result")
            model.dismiss(notice.id)
            precondition(!model.expanded && model.height == 56 && model.notices.isEmpty)
            let now = Date()
            var old = notice; old.id = "old"; old.receivedAt = now.addingTimeInterval(-1800)
            var fresh = notice; fresh.id = "fresh"; fresh.receivedAt = now.addingTimeInterval(-60)
            var newer = notice; newer.id = "newer"; newer.receivedAt = now
            model.apply(snapshot,finished:[old,fresh])
            model.selecting = true; model.toggleSelection("old")
            model.apply(snapshot,finished:[newer])
            precondition(model.selectedResults == ["old"],"new results must not become implicitly selected")
            model.clearSelected()
            precondition(Set(model.notices.map(\.id)) == ["fresh","newer"] && model.selectedResults.isEmpty)
            model.selecting = true; model.selectAllResults()
            precondition(model.selectedResults.count == 2)
            model.selectAllResults(); precondition(model.selectedResults.isEmpty)
            model.clearAll(); precondition(model.notices.isEmpty && !model.expanded)
            model.apply(snapshot,finished:[old,fresh])
            precondition(model.retention == .disabled && model.cleanupExpired(now:now) == 0)
            model.paused = true
            model.setRetention(.thirtyMinutes)
            precondition(!model.notices.contains(where: { $0.id == "old" }) && model.notices.contains(where: { $0.id == "fresh" }))
            precondition(DashboardModel(settings:testSettings).retention == .thirtyMinutes,"cleanup setting must persist")
            model.selectedResults = ["fresh"]; model.selecting = true
            precondition(model.cleanupExpired(now:now.addingTimeInterval(1740)) == 1,"boundary expiry and paused refresh cleanup")
            precondition(model.selectedResults.isEmpty && !model.expanded)
            model.setRetention(.disabled); model.shutdown()
            let testSession = InteractionSession(target:InteractionTarget(host:"local",sessionId:"fixture",name:"fixture",workspace:"fixture"),supported:true,epoch:"fixture-epoch",fence:2,canSend:true,waitingKey:"turn")
            model.interactionLoading = true // No real Orca reads in the isolated model test.
            model.openConversation(testSession.target)
            precondition(model.tab == 4 && model.width == 440 && model.height == 600 && model.editingInteraction)
            model.apply(snapshot,finished:[notice])
            precondition(model.tab == 4 && model.editingInteraction,"completion must not replace an active input form")
            model.closeInteractionEditor(); precondition(!model.editingInteraction)
            let posted = InteractionBridge.payload(session:testSession,text:"fixture text")
            let postKey = "local:fixture:message:turn"
            model.pendingInteractions[postKey] = PendingInteraction(payload:posted,accepted:true)
            model.apply(snapshot,finished:[])
            precondition(model.pendingInteractions[postKey]?.accepted == true,"accepted reply remains fenced against double-click")
            model.collapse(); precondition(model.height == 56)
            print("PASS: interaction editor protects drafts; active form survives completion; accepted reply remains fenced")
            print("PASS: compact/default completion; selected/all cleanup; new-result selection isolation; disabled/expiry boundary; pause-independent cleanup; persisted retention; automatic collapse")
            exit(0)
        }
        if CommandLine.arguments.contains("--check-stats") {
            let snapshot = SnapshotLoader().load(previous:DashboardSnapshot(),forceDiscovery:true)
            let stats = AnalyticsLoader().load(snapshot:snapshot,range:"7d")
            print("Available token total: \(stats.totalTokens.map(String.init(describing:)) ?? "hidden")")
            print("Model rows: \(stats.models.count); quota gauges: \(stats.quotas.count); task rows: \(stats.tasks.filter { $0.error == nil }.count)")
            exit(0)
        }
        if CommandLine.arguments.contains("--check") {
            let snapshot = SnapshotLoader().load(previous:DashboardSnapshot(),forceDiscovery:true)
            let result: [String:Any] = ["runtimeReady":snapshot.runtime?.reachable ?? false,"bots":snapshot.bots.count,"needsYouItems":snapshot.needsYou.count,"needsYouErrors":snapshot.needsYouErrors,"recentConversations":snapshot.bots.filter { snapshot.conversation(for:$0) != nil }.count,"conversationErrors":snapshot.bots.compactMap(\.conversationError),"ongoingBots":snapshot.bots.filter { let a = snapshot.botActivity($0); return a == .working || a == .attention }.count,"hosts":snapshot.hosts.map { ["name":$0.name,"reachable":$0.reachable,"workspaces":$0.workspaces.count] as [String:Any] }]
            if let d = try? JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]),let s = String(data:d,encoding:.utf8) { print(s) }
            exit(snapshot.runtime?.reachable == true ? 0 : 1)
        }
        let app = NSApplication.shared; let delegate = AppDelegate(); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
