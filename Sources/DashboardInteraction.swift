import Foundation

struct InteractionTarget: Identifiable, Hashable {
    var host: String; var sessionId: String; var name: String; var workspace: String
    var replyPreview = ""
    var replyHint = false
    var id: String { host + ":" + sessionId }
    var wire: [String:Any] { ["host":host,"sessionId":sessionId] }
}
struct PromptOption: Identifiable, Decodable {
    var id: String; var label: String; var description: String?; var preview: String?; var intent: String?
}
struct FreeTextSpec: Decodable { var allowEmpty: Bool?; var multiline: Bool?; var initialValue: String?; var placeholder: String? }
struct PromptQuestion: Identifiable, Decodable {
    var id: String; var question: String; var header: String?; var multiSelect: Bool?
    var options: [PromptOption]; var freeTextQuestionId: String?; var freeTextInput: FreeTextSpec?; var skippable: Bool?
}
struct PromptResolution: Decodable { var state: String }
struct PromptBody: Decodable {
    var kind: String; var title: String?; var question: String?; var description: String?
    var detail: String?; var decisionReason: String?; var blockedPath: String?; var personOnly: Bool?; var subjectJSON: String?
    var options: [PromptOption]; var questions: [PromptQuestion]?
    var freeTextQuestionId: String?; var freeTextInput: FreeTextSpec?; var resolution: PromptResolution
    var formQuestions: [PromptQuestion] {
        questions ?? [PromptQuestion(id:freeTextQuestionId ?? "q1",question:question ?? "",multiSelect:false,options:options,freeTextQuestionId:freeTextQuestionId,freeTextInput:freeTextInput)]
    }
}
struct InteractivePrompt: Identifiable, Decodable {
    var itemId: String; var revision: Int; var body: PromptBody; var shortened: Bool?
    var id: String { itemId + ":" + String(revision) }
}
struct InteractionSession: Identifiable {
    var target: InteractionTarget; var supported = false; var epoch = ""; var fence = 0
    var requests: [InteractivePrompt] = []; var canSend = false; var waitingKey = ""; var compatibility: String?; var error: String?
    var id: String { target.id }
    static func parse(_ r: [String:Any],target: InteractionTarget) throws -> InteractionSession {
        var value = InteractionSession(target:target)
        value.supported = r["supported"] as? Bool == true
        value.epoch = r["epoch"] as? String ?? ""; value.fence = r["fence"] as? Int ?? 0
        value.canSend = r["canSend"] as? Bool == true
        value.waitingKey = r["waitingKey"] as? String ?? ""
        value.compatibility = r["compatibility"] as? String
        if !value.supported { value.error = "终端或未打开的会话，请在 Orca 中处理"; return value }
        guard !value.epoch.isEmpty,value.fence > 0, let rows = r["requests"] as? [[String:Any]] else { throw AdapterError(message:"会话操作信息不可用") }
        value.requests = try JSONDecoder().decode([InteractivePrompt].self,from:JSONSerialization.data(withJSONObject:rows))
            .filter { !$0.itemId.isEmpty && $0.revision > 0 && $0.shortened != true && ["approval","question"].contains($0.body.kind) && $0.body.resolution.state == "pending" }
        return value
    }
}
struct QuestionAnswer {
    var questionId: String; var optionIds: [String]; var other: String?
    var wire: [String:Any] { var r: [String:Any] = ["questionId":questionId,"optionIds":optionIds]; if let other { r["other"] = other }; return r }
}
enum InteractionRules {
    static func valid(_ questions: [PromptQuestion],answers: [QuestionAnswer]) -> Bool {
        guard questions.count == answers.count, Set(answers.map(\.questionId)).count == answers.count else { return false }
        var any = false
        for q in questions {
            guard let a = answers.first(where: { $0.questionId == q.id }),Set(a.optionIds).count == a.optionIds.count,
                  a.optionIds.allSatisfy({ id in q.options.contains { $0.id == id } }) else { return false }
            if let other = a.other,other.utf8.count > 65536 { return false }
            let hasOther = a.other.map { q.freeTextInput?.allowEmpty == true || !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty } ?? false
            if hasOther && q.freeTextQuestionId == nil { return false }
            let count = a.optionIds.count + (hasOther ? 1 : 0)
            if count == 0 { if q.skippable != true { return false } }
            else { any = true; if q.multiSelect != true && count != 1 { return false } }
        }
        return any
    }
    static func targets(_ snapshot: DashboardSnapshot) -> [InteractionTarget] {
        var result: [InteractionTarget] = []; var seen = Set<String>()
        for host in snapshot.hosts where host.reachable {
            for w in host.workspaces {
                for agent in w.allAgents where agent.activity == .attention || agent.replyNeeded {
                    let target = InteractionTarget(host:host.name,sessionId:agent.id,name:w.bot ?? agent.name,workspace:w.name,replyPreview:agent.replyNeeded ? String(agent.reply.suffix(2200)) : "",replyHint:agent.replyNeeded)
                    if seen.insert(target.id).inserted { result.append(target) }
                }
            }
        }
        return result
    }
}
struct PendingInteraction {
    var payload: [String:Any]; var accepted = false
}
final class InteractionBridge {
    func call(_ payload: [String:Any]) throws -> [String:Any] {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("orca-interaction.cjs"),FileManager.default.fileExists(atPath:url.path) else { throw AdapterError(message:"缺少交互桥") }
        let data = try JSONSerialization.data(withJSONObject:payload)
        guard data.count <= 1048576 else { throw AdapterError(message:"输入过长") }
        let helper = "/Applications/Orca.app/Contents/Helpers/Orca Agents.app/Contents/MacOS/Orca Agents"
        let process = Process(); process.executableURL = URL(fileURLWithPath:FileManager.default.isExecutableFile(atPath:helper) ? helper : "/Applications/Orca.app/Contents/MacOS/Orca")
        process.arguments = [url.path]
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ORCA_") }; env["ELECTRON_RUN_AS_NODE"] = "1"; process.environment = env
        let input = Pipe(),output = Pipe(); process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value:0); process.terminationHandler = { _ in done.signal() }
        try process.run()
        let buffer = InteractionDataBuffer(),reads = DispatchGroup(); reads.enter()
        DispatchQueue.global(qos:.utility).async { buffer.set(output.fileHandleForReading.readDataToEndOfFile()); reads.leave() }
        input.fileHandleForWriting.write(data); try? input.fileHandleForWriting.close()
        if done.wait(timeout:.now()+25) == .timedOut {
            if process.isRunning { process.terminate() }; if done.wait(timeout:.now()+1) == .timedOut,process.isRunning { kill(process.processIdentifier,SIGKILL) }
            throw AdapterError(message:"提交回执不确定，勿重复发送；请核对原提交或在 Orca 中确认")
        }
        guard reads.wait(timeout:.now()+2) == .success else { throw AdapterError(message:"回执读取超时，勿重复发送") }
        return try SnapshotParser.result(buffer.get())
    }
    func read(_ target: InteractionTarget) throws -> InteractionSession {
        try InteractionSession.parse(call(["action":"read","target":target.wire]),target:target)
    }
    static func payload(session: InteractionSession,prompt: InteractivePrompt? = nil,optionId: String? = nil,answers: [QuestionAnswer]? = nil,text: String? = nil) -> [String:Any] {
        let operation = String(Int64(Date().timeIntervalSince1970*1000)) + "-" + UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        var r: [String:Any] = ["target":session.target.wire,"operationId":operation,"epoch":session.epoch,"fence":session.fence,"waitingKey":session.waitingKey]
        if let compatibility = session.compatibility { r["compatibility"] = compatibility; r["requestId"] = UUID().uuidString.lowercased() }
        if let prompt {
            r["action"] = "respond"; r["itemId"] = prompt.itemId; r["revision"] = prompt.revision; r["kind"] = prompt.body.kind
            if let optionId { r["optionId"] = optionId }; if let answers { r["answers"] = answers.map(\.wire) }
        } else { r["action"] = "send"; r["text"] = text ?? "" }
        return r
    }
}
private final class InteractionDataBuffer {
    private let lock = NSLock(); private var data = Data()
    func set(_ value:Data) { lock.lock(); data = value; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}
