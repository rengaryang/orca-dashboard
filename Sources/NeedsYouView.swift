import AppKit
import SwiftUI

struct NeedsYouItemView: View {
    @ObservedObject var model:DashboardModel
    let item:BotNeedsReply
    @State private var selected:[Int:Set<Int>] = [:]
    @State private var typed:[Int:String] = [:]
    @State private var other:Set<Int> = []
    @State private var copied = false
    private var current:Bool { model.snapshot.needsYou.contains { $0.changeKey == item.changeKey } }
    private var draft:String {
        item.decisions.enumerated().compactMap { index,decision in
            let words = other.contains(index) ? typed[index,default:""] : decision.replies.enumerated().filter { selected[index,default:[]].contains($0.offset) }.map { $0.element.label }.joined(separator:"；")
            guard !words.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
            return item.decisions.count > 1 ? decision.question + " → " + words : words
        }.joined(separator:"\n")
    }
    private func beginEditing() { model.activeInteractionID = item.id; model.onInteractionEditing?(true); copied = false }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label(item.botName,systemImage:"hand.raised.fill").font(.system(size:12,weight:.semibold)).foregroundStyle(.orange)
                Spacer()
                Text("#\(item.number) · 需要你").font(.system(size:10)).foregroundStyle(.orange)
            }
            Text(item.title).font(.system(size:13,weight:.semibold))
            Text("当前事项的问题与选项 · 与 Orca 需要你列表一致").font(.system(size:10)).foregroundStyle(.secondary)
            Text(safeConversationText(item.context)).font(.system(size:11)).textSelection(.enabled)
            ForEach(Array(item.decisions.enumerated()),id:\.offset) { index,decision in
                VStack(alignment:.leading,spacing:7) {
                    Text(safeConversationText(decision.question)).font(.system(size:12,weight:.semibold))
                    if decision.multi == true { Text("可多选").font(.system(size:9)).foregroundStyle(.secondary) }
                    ForEach(Array(decision.replies.enumerated()),id:\.offset) { oi,option in
                        Button {
                            beginEditing(); other.remove(index)
                            var values = selected[index,default:[]]
                            if values.contains(oi) { values.remove(oi) }
                            else { if decision.multi != true { values.removeAll() }; values.insert(oi) }
                            selected[index] = values
                        } label: {
                            HStack(alignment:.top,spacing:7) {
                                Image(systemName:selected[index,default:[]].contains(oi) ? "checkmark.circle.fill" : "circle")
                                VStack(alignment:.leading,spacing:4) {
                                    Text(safeConversationText(option.label)).fixedSize(horizontal:false,vertical:true)
                                    if let detail = option.detail { Text(safeConversationText(detail)).font(.system(size:10)).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                if option.recommended == true { Image(systemName:"star.fill").foregroundStyle(.blue).help("Orca 标记的推荐项，未自动选择") }
                            }.padding(8).background(Color.white.opacity(0.035),in:RoundedRectangle(cornerRadius:7))
                        }.buttonStyle(.plain).disabled(!current)
                    }
                    Toggle("其他 / 自己填写",isOn:Binding(get:{other.contains(index)},set:{ enabled in
                        beginEditing(); if enabled { other.insert(index); selected[index] = [] } else { other.remove(index) }
                    })).toggleStyle(.checkbox).font(.system(size:11)).disabled(!current)
                    if other.contains(index) {
                        TextField("针对这个问题填写回答",text:Binding(get:{typed[index,default:""]},set:{beginEditing();typed[index]=$0}),axis:.vertical)
                            .lineLimit(2...5).textFieldStyle(.roundedBorder).font(.system(size:11)).disabled(!current)
                    }
                }.padding(9).background(Color.orange.opacity(0.055),in:RoundedRectangle(cornerRadius:8))
            }
            if !draft.isEmpty {
                Text("待复制的回答（未提交）").font(.system(size:10)).foregroundStyle(.secondary)
                Text(safeConversationText(draft)).font(.system(size:11)).textSelection(.enabled)
            }
            Text("该事项必须通过 Orca 的主人入口回复。此处选择仅生成草稿，不会发送，也不会改变事项状态。")
                .font(.system(size:10)).foregroundStyle(.orange)
            HStack {
                Button(copied ? "已复制，未发送" : "复制回答") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(draft,forType:.string); copied = true
                }.disabled(!current || draft.isEmpty)
                Spacer()
                Button("在 Orca 处理 #\(item.number)") { NSWorkspace.shared.open(URL(fileURLWithPath:"/Applications/Orca.app")) }
            }.font(.system(size:11)).foregroundStyle(Color(red:0.38,green:0.90,blue:0.76)).buttonStyle(.plain)
            Text(item.host + " · 原事项 #\(item.number)").font(.system(size:9)).foregroundStyle(.secondary)
        }.padding(12).background(Color.white.opacity(0.045),in:RoundedRectangle(cornerRadius:11))
    }
}
