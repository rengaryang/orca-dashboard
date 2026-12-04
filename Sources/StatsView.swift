import SwiftUI
import Charts

private let teal = Color(red:0.38,green:0.90,blue:0.76)
private let blue = Color(red:0.48,green:0.64,blue:1)
private let soft = Color.white.opacity(0.44)
private func compact(_ n: Double) -> String {
    if n >= 1_000_000 { return String(format:"%.2fM",n/1_000_000) }
    if n >= 1000 { return String(format:"%.1fK",n/1000) }
    return String(format:"%.0f",n)
}
struct StatsView: View {
    @ObservedObject var model: DashboardModel
    private var stats: AnalyticsSnapshot { model.analytics }
    private var tasks: [TaskStats] { stats.tasks.filter { $0.error == nil } }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    Text("运行洞察").font(.system(size:19,weight:.semibold))
                    Text("ORCA ANALYTICS").font(.system(size:8,design:.monospaced)).tracking(2).foregroundStyle(soft)
                }
                Spacer()
                Menu {
                    ForEach(["7d","30d","90d","all"],id:\.self) { r in
                        Button(r == "all" ? "全部时间" : "最近 " + r.dropLast() + " 天") { model.statsRange = r; model.refreshStats(force:true) }
                    }
                } label: { Text(model.statsRange == "all" ? "全部时间" : "近 " + model.statsRange.dropLast() + " 天").font(.system(size:10)).foregroundStyle(teal) }.menuStyle(.borderlessButton).fixedSize()
                Button { model.refreshStats(force:true) } label: { Image(systemName:"arrow.clockwise").foregroundStyle(soft) }.buttonStyle(.plain).disabled(model.statsLoading).accessibilityLabel("刷新统计")
            }
            HStack(spacing:9) {
                if let total = stats.totalTokens { metric("已采集 TOKENS",compact(total),teal) }
                if !tasks.isEmpty { metric("BOT 工作项",String(tasks.reduce(0) { $0 + $1.total }),blue) }
                if !model.snapshot.hosts.isEmpty { metric("在线环境","\(model.snapshot.hosts.filter(\.reachable).count)/\(model.snapshot.hosts.count)",.orange) }
            }
            if model.statsLoading { HStack { ProgressView().controlSize(.small); Text("同步统计…").font(.system(size:10)).foregroundStyle(soft) } }
            if !stats.daily.isEmpty {
                section("TOKEN 趋势",subtitle:"Orca 范围 · 已采集提供商") {
                    Chart(stats.daily) { p in
                        BarMark(x:.value("日期",p.day),y:.value("Tokens",p.tokens)).foregroundStyle(LinearGradient(colors:[teal,blue],startPoint:.top,endPoint:.bottom)).cornerRadius(3)
                    }.chartXAxis { AxisMarks(values:.automatic(desiredCount:4)) }.chartYAxis { AxisMarks(position:.leading) }.frame(height:100)
                }
            }
            if !stats.models.isEmpty {
                section("模型用量分布",subtitle:"按提供商 / 环境区分，缓存不重复累计") {
                    ForEach(Array(stats.models.prefix(10).enumerated()),id:\.element.id) { index,m in
                        VStack(alignment:.leading,spacing:5) {
                            HStack { Text(m.model.isEmpty ? "未命名模型" : m.model).font(.system(size:11,weight:.medium)); Spacer(); Text(compact(m.total)).font(.system(size:12,weight:.semibold,design:.rounded)).foregroundStyle(teal) }
                            GeometryReader { g in ZStack(alignment:.leading) { Capsule().fill(Color.white.opacity(0.06)); Capsule().fill(index % 2 == 0 ? teal : blue).frame(width:g.size.width * min(1,m.total / max(1,stats.models.first?.total ?? 1))) } }.frame(height:5)
                            Text(m.host + " · " + m.provider.replacingOccurrences(of:"Usage",with:"") + " · 输入 " + compact(m.input) + " / 输出 " + compact(m.output)).font(.system(size:8)).foregroundStyle(soft)
                        }
                    }
                }
            }
            if !stats.quotas.isEmpty {
                section("额度仪表",subtitle:"账户 / 提供商共享窗口 · 不是单模型额度") {
                    LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
                        ForEach(stats.quotas) { q in
                            VStack(alignment:.leading,spacing:8) {
                                HStack(spacing:9) {
                                    ZStack {
                                        Circle().stroke(Color.white.opacity(0.07),lineWidth:5)
                                        Circle().trim(from:0,to:min(1,max(0,q.used/100))).stroke(q.used > 85 ? .orange : teal,style:StrokeStyle(lineWidth:5,lineCap:.round)).rotationEffect(.degrees(-90))
                                        Text(String(format:"%.0f%%",q.used)).font(.system(size:10,weight:.semibold,design:.rounded))
                                    }.frame(width:42,height:42)
                                    VStack(alignment:.leading,spacing:4) { Text(q.provider.uppercased()).font(.system(size:10,weight:.semibold)); Text(q.label).font(.system(size:9)).foregroundStyle(soft); Text(q.host).font(.system(size:8)).foregroundStyle(soft) }
                                }
                                if let reset = q.resetsAt { Text("重置 " + reset.formatted(date:.abbreviated,time:.shortened)).font(.system(size:8)).foregroundStyle(soft) }
                                if let update = q.updatedAt { Text("快照 " + update.formatted(date:.omitted,time:.shortened)).font(.system(size:8)).foregroundStyle(soft) }
                            }.frame(maxWidth:.infinity,alignment:.leading).padding(8).background(Color.white.opacity(0.025),in:RoundedRectangle(cornerRadius:8))
                        }
                    }
                }
            }
            if !model.snapshot.bots.isEmpty {
                section("BOT 实时状态",subtitle:"当前执行与等待 · 与历史工作项分开统计") {
                    LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:8) {
                        ForEach(model.snapshot.bots) { bot in
                            let activity = model.snapshot.botActivity(bot)
                            let active = activity == .working || activity == .attention
                            VStack(alignment:.leading,spacing:6) {
                                HStack { Circle().fill(active ? teal : soft).frame(width:5,height:5); Text(bot.name).font(.system(size:10,weight:.semibold)).lineLimit(1) }
                                Text(activity.title).font(.system(size:15,weight:.semibold,design:.rounded)).foregroundStyle(active ? teal : soft)
                                Text(bot.host).font(.system(size:8)).foregroundStyle(soft)
                            }.frame(maxWidth:.infinity,alignment:.leading).padding(10).background(Color.white.opacity(0.025),in:RoundedRectangle(cornerRadius:8))
                        }
                    }
                }
            }
            if !tasks.isEmpty {
                section("BOT 执行情况",subtitle:"Orca 保留的全部工作项 · 不按上方 Token 日期筛选") {
                    ForEach(tasks) { task in
                        VStack(alignment:.leading,spacing:7) {
                            HStack { Text(task.bot).font(.system(size:11,weight:.semibold)); Spacer(); Text("\(task.total) 项").font(.system(size:10)).foregroundStyle(soft) }
                            if task.total > 0 {
                                GeometryReader { g in
                                    HStack(spacing:2) {
                                        ForEach(Array([(task.completed,teal),(task.running,blue),(task.waiting,Color.orange),(task.failed,Color.red),(task.other,Color.gray)].enumerated()),id:\.offset) { _,item in
                                            if item.0 > 0 { RoundedRectangle(cornerRadius:3).fill(item.1).frame(width:max(2,(g.size.width - 8) * CGFloat(item.0)/CGFloat(max(1,task.total)))) }
                                        }
                                    }.background(Color.white.opacity(0.05),in:RoundedRectangle(cornerRadius:3))
                                }.frame(height:7)
                            }
                            HStack(spacing:10) { label("完成",task.completed,teal); label("执行",task.running,blue); label("等待",task.waiting,.orange); label("异常/取消",task.failed,.red) }
                            Text(task.host).font(.system(size:8)).foregroundStyle(soft)
                        }.padding(.vertical,4)
                    }
                }
            }
            if let time = stats.fetchedAt { Text("更新 " + time.formatted(date:.omitted,time:.standard) + " · 仅显示实际采集的数据").font(.system(size:8)).foregroundStyle(soft) }
        }.padding(3)
    }
    private func metric(_ title:String,_ value:String,_ color:Color) -> some View {
        VStack(alignment:.leading,spacing:8) { Text(title).font(.system(size:8,weight:.medium)).foregroundStyle(soft); Text(value).font(.system(size:24,weight:.semibold,design:.rounded)).foregroundStyle(color).monospacedDigit() }.frame(maxWidth:.infinity,alignment:.leading).padding(12).background(color.opacity(0.07),in:RoundedRectangle(cornerRadius:11))
    }
    private func section<Content:View>(_ title:String,subtitle:String,@ViewBuilder content:() -> Content) -> some View {
        VStack(alignment:.leading,spacing:10) { Text(title).font(.system(size:12,weight:.semibold)); Text(subtitle).font(.system(size:8)).foregroundStyle(soft); content() }.frame(maxWidth:.infinity,alignment:.leading).padding(13).background(Color.white.opacity(0.035),in:RoundedRectangle(cornerRadius:12)).overlay(RoundedRectangle(cornerRadius:12).stroke(Color.white.opacity(0.05)))
    }
    private func label(_ name:String,_ count:Int,_ color:Color) -> some View { HStack(spacing:3) { Circle().fill(color).frame(width:4,height:4); Text("\(name) \(count)").font(.system(size:8)).foregroundStyle(soft) } }
}
