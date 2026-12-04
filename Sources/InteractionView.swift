import SwiftUI
import AppKit

private let interactionAccent = Color(red:0.38,green:0.90,blue:0.76)
struct InteractionView: View {
    @ObservedObject var model: DashboardModel
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("需要你处理",systemImage:"hand.raised.fill").font(.system(size:13,weight:.semibold)).foregroundStyle(.orange)
                Spacer()
                Button("刷新") { model.refresh(force:true); model.refreshInteractions() }.disabled(model.refreshing || model.interactionLoading)
            }
            Text("Bot 需要你事项以 Orca 当前状态为准；不会根据历史聊天推测。")
                .font(.system(size:10)).foregroundStyle(.secondary)
            ForEach(model.snapshot.needsYou) { item in
                NeedsYouItemView(model:model,item:item).id(item.changeKey)
            }
            ForEach(model.snapshot.needsYouErrors,id:\.self) { error in
                Text(error).font(.system(size:10)).foregroundStyle(.orange)
            }
            if model.interactionLoading { ProgressView().controlSize(.small) }
            if model.snapshot.needsYou.isEmpty && model.interactions.isEmpty && !model.interactionLoading && model.snapshot.needsYouErrors.isEmpty {
                Text("暂无需要你事项或确认请求").foregroundStyle(.secondary).padding(.vertical,22)
            }
            if !model.interactions.isEmpty { Text("会话输入 / 工具请求（与 Bot 事项分开）").font(.system(size:11,weight:.semibold)) }
            ForEach(model.interactions.filter { s in !model.snapshot.needsYou.contains { $0.host == s.target.host && $0.chatId == s.target.sessionId } }) { session in
                VStack(alignment:.leading,spacing:9) {
                    HStack {
                        Circle().fill(.orange).frame(width:6,height:6)
                        Text(session.target.name).font(.system(size:12,weight:.semibold))
                        Spacer()
                        Text(session.target.host).font(.system(size:9)).foregroundStyle(.secondary)
                    }
                    Text(session.target.workspace).font(.system(size:10)).foregroundStyle(.secondary)
                    if session.compatibility == "agent-send" {
                        Text("兼容会话回复 · 不支持在此审批工具权限").font(.system(size:10)).foregroundStyle(.secondary)
                    }
                    if let error = session.error {
                        Text(error).font(.system(size:11)).foregroundStyle(.orange)
                        Text("打开 Orca 对应 Bot / 工作区继续处理").font(.system(size:10)).foregroundStyle(.secondary)
                        Button("打开 Orca") { NSWorkspace.shared.open(URL(fileURLWithPath:"/Applications/Orca.app")) }.font(.system(size:11)).foregroundStyle(interactionAccent)
                    } else {
                        ForEach(session.requests) { prompt in
                            PromptForm(model:model,session:session,prompt:prompt).id(session.id+":"+prompt.id)
                        }
                        if session.canSend { WaitingReplyForm(model:model,session:session).id(session.id + session.waitingKey) }
                        if session.requests.isEmpty && !session.canSend {
                            Text("暂未取得可操作请求。可刷新或在 Orca 中核对。")
                                .font(.system(size:10)).foregroundStyle(.secondary)
                        }
                    }
                }.padding(11).background(Color.white.opacity(0.045),in:RoundedRectangle(cornerRadius:10))
            }
            if model.editingInteraction {
                Button("结束编辑，恢复自动隐藏") { model.closeInteractionEditor() }
                    .font(.system(size:10)).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain)
    }
}
struct PromptForm: View {
    @ObservedObject var model: DashboardModel
    let session: InteractionSession
    let prompt: InteractivePrompt
    @State private var approvalChoice: String?
    @State private var selections: [String:Set<String>] = [:]
    @State private var typed: [String:String] = [:]
    @State private var useText = Set<String>()
    var key: String { session.id + ":" + prompt.id }
    var disabled: Bool { model.interactionLoading || model.interactionSending.contains(key) || model.pendingInteractions[key] != nil }
    var answers: [QuestionAnswer] {
        prompt.body.formQuestions.map { q in
            QuestionAnswer(questionId:q.id,optionIds:q.options.map(\.id).filter { selections[q.id,default:[]].contains($0) },other:useText.contains(q.id) ? typed[q.id,default:""] : nil)
        }
    }
    private func editing() {
        model.activeInteractionID = session.id; model.onInteractionEditing?(true)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            Text(safeConversationText(prompt.body.title ?? prompt.body.question ?? "请求确认")).font(.system(size:12,weight:.semibold))
            if prompt.body.kind == "approval" {
                ForEach([prompt.body.description,prompt.body.detail,prompt.body.decisionReason,prompt.body.blockedPath,prompt.body.subjectJSON].compactMap { $0 },id:\.self) { text in
                    Text(safeConversationText(text)).font(.system(size:10)).textSelection(.enabled)
                }
                if prompt.body.personOnly == true {
                    Text("这项确认要求在 Orca 中由本人处理").font(.system(size:11)).foregroundStyle(.orange)
                    Button("打开 Orca") { NSWorkspace.shared.open(URL(fileURLWithPath:"/Applications/Orca.app")) }
                } else {
                    ForEach(prompt.body.options) { option in
                        choice(option,selected:approvalChoice == option.id,multiple:false) { editing(); approvalChoice = option.id }
                    }
                    Button("提交选择") { model.submitInteraction(session:session,prompt:prompt,optionId:approvalChoice) }
                        .disabled(approvalChoice == nil || disabled).foregroundStyle(interactionAccent)
                }
            } else {
                ForEach(prompt.body.formQuestions) { question in
                    VStack(alignment:.leading,spacing:7) {
                        if prompt.body.questions != nil { Text(safeConversationText(question.question)).font(.system(size:11,weight:.medium)) }
                        if question.multiSelect == true { Text("可多选").font(.system(size:9)).foregroundStyle(.secondary) }
                        ForEach(question.options) { option in
                            choice(option,selected:selections[question.id,default:[]].contains(option.id),multiple:question.multiSelect == true) {
                                editing()
                                var selected = selections[question.id,default:[]]
                                if selected.contains(option.id) { selected.remove(option.id) }
                                else { if question.multiSelect != true { selected.removeAll(); useText.remove(question.id) }; selected.insert(option.id) }
                                selections[question.id] = selected
                            }
                        }
                        if question.freeTextQuestionId != nil {
                            Toggle("输入文字",isOn:Binding(get:{useText.contains(question.id)},set:{ enabled in
                                editing()
                                if enabled { useText.insert(question.id); if question.multiSelect != true { selections[question.id] = [] } }
                                else { useText.remove(question.id) }
                            })).font(.system(size:10)).toggleStyle(.checkbox).disabled(disabled)
                            if useText.contains(question.id) {
                                TextField(question.freeTextInput?.placeholder ?? "输入你的回答",text:Binding(get:{typed[question.id,default:""]},set:{editing();typed[question.id] = $0}),axis:.vertical)
                                    .lineLimit(2...5).textFieldStyle(.roundedBorder).font(.system(size:11)).disabled(disabled)
                                    .onTapGesture { editing() }
                            }
                        }
                    }
                }
                Button("提交回答") { model.submitInteraction(session:session,prompt:prompt,answers:answers) }
                    .disabled(disabled || !InteractionRules.valid(prompt.body.formQuestions,answers:answers)).foregroundStyle(interactionAccent)
            }
            InteractionReceipt(model:model,key:key)
        }.padding(10).background(Color.orange.opacity(0.065),in:RoundedRectangle(cornerRadius:8))
            .font(.system(size:11))
    }
    private func choice(_ option:PromptOption,selected:Bool,multiple:Bool,action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack(alignment:.top,spacing:7) {
                Image(systemName:selected ? (multiple ? "checkmark.square.fill" : "largecircle.fill.circle") : (multiple ? "square" : "circle")).foregroundStyle(selected ? interactionAccent : .secondary)
                VStack(alignment:.leading,spacing:3) {
                    Text(safeConversationText(option.label))
                    if let description = option.description { Text(safeConversationText(description)).font(.system(size:10)).foregroundStyle(.secondary) }
                    if let preview = option.preview { Text(safeConversationText(preview)).font(.system(size:10)).textSelection(.enabled) }
                }
                Spacer()
            }.padding(7).background(selected ? interactionAccent.opacity(0.08) : Color.white.opacity(0.025),in:RoundedRectangle(cornerRadius:6))
        }.disabled(disabled)
    }
}
struct WaitingReplyForm: View {
    @ObservedObject var model: DashboardModel
    let session: InteractionSession
    @State private var reply = ""
    var key: String { session.id + ":message:" + session.waitingKey }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("会话回复").font(.system(size:11,weight:.semibold))
            TextField("输入回复（不代替工具权限确认）",text:$reply,axis:.vertical).lineLimit(2...5)
                .textFieldStyle(.roundedBorder).font(.system(size:11))
                .onTapGesture { model.activeInteractionID = session.id; model.onInteractionEditing?(true) }
                .onChange(of:reply) { _ in model.activeInteractionID = session.id; model.onInteractionEditing?(true) }
                .disabled(model.pendingInteractions[key] != nil)
            Button("发送到此会话") { model.submitInteraction(session:session,text:reply) }
                .disabled(model.interactionLoading || model.pendingInteractions[key] != nil || reply.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || reply.utf8.count > 65536)
                .foregroundStyle(interactionAccent).font(.system(size:11))
            InteractionReceipt(model:model,key:key)
        }
    }
}
struct InteractionReceipt: View {
    @ObservedObject var model: DashboardModel
    let key: String
    var body: some View {
        if let message = model.interactionMessages[key] {
            Text(message).font(.system(size:10)).foregroundStyle(.secondary)
            if let pending = model.pendingInteractions[key],!pending.accepted,!model.interactionSending.contains(key) {
                Button("核对原提交（同一操作，不新建回复）") { model.retryInteraction(key) }
                    .font(.system(size:10)).foregroundStyle(.orange)
            }
        }
    }
}
