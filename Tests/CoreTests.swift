import Foundation
import CoreGraphics
@main struct CoreTests {
    static func main() throws {
        var assertions = 0
        func check(_ condition: Bool,_ message: String) {
            assertions += 1
            guard condition else { fputs("FAIL: \(message)\n",stderr); exit(1) }
        }
        check(Activity.from("working") == .working,"working")
        check(Activity.from("blocked") == .attention,"blocked")
        check(Activity.from("waiting") == .attention,"waiting")
        check(Activity.from("new-unknown-state") == .unknown,"unknown not idle")
        check(Activity.from("done") == .done,"done distinct from running")
        let botsData = Data(#"{"ok":true,"result":{"bots":[{"id":"a","name":"worker","agent":"omp","paused":true,"server":{"on":"server"}}]}}"#.utf8)
        let bots = try SnapshotParser.bots(SnapshotParser.result(botsData))
        check(bots.first?.host == "server","remote bot host")
        check(bots.first?.paused == true,"paused config preserved")
        let w: [String: Any] = ["worktrees": [
            ["worktreeId":"a","displayName":"folder","workspaceKind":"folder-workspace","bot":"worker","botHome":true,"sidebarStatus":"working","workspaceStatus":"in-progress","agents":[["orcaSessionId":"a1","state":"done","children":[["orcaSessionId":"c1","state":"blocked"]]]]],
            ["worktreeId":"b","displayName":"git","isArchived":false,"sidebarStatus":"inactive","workspaceStatus":"in-progress"],
            ["worktreeId":"c","isArchived":true]
        ]]
        let rows = try SnapshotParser.workspaces(w,host:"server")
        check(rows.count == 2,"archived excluded, folders included")
        check(rows[0].activity == .attention,"child blocking takes priority")
        check(rows[0].allAgents.count == 2,"child agents counted")
        check(rows[1].activity == .idle,"workflow in-progress is not live working")
        var snapshot = DashboardSnapshot()
        snapshot.bots = bots
        snapshot.hosts = [HostSnapshot(name:"server",workspaces:rows,fetchedAt:Date(),error:nil,truncated:false)]
        check(snapshot.botActivity(bots[0]) == .attention,"associate bot-owned workspaces")
        snapshot.hosts[0].error = "offline"
        check(snapshot.botActivity(bots[0]) == .unknown,"offline never idle/working")
        do { _ = try SnapshotParser.result(Data(#"{"ok":false,"error":{"message":"denied"}}"#.utf8)); check(false,"reject error envelope") }
        catch { check(error.localizedDescription == "denied","error message") }
        do { _ = try SnapshotParser.workspaces([:],host:"local"); check(false,"missing workspaces") }
        catch { check(true,"missing workspaces is error not empty") }
        let chats = try SnapshotParser.latestChat(["chats":[
            ["id":"older","lastActivityAt":1000,"lastAsked":"old","lastSaid":"old reply"],
            ["id":"newer","lastActivityAt":2000,"lastAsked":"new question","lastSaid":"new answer"],
            ["id":"closed","lastActivityAt":3000,"closed":true]
        ]])
        check(chats?.sessionId == "newer","latest open conversation selected")
        check(chats?.asked == "new question" && chats?.said == "new answer","question and answer preserved")
        let full = try SnapshotParser.fullConversation(["entries":[["kind":"message","role":"assistant","text":"complete result"]]],fallback:chats!)
        check(full.said == "complete result" && full.fullReply,"full completion reply replaces preview")
        var eventSnapshot = DashboardSnapshot()
        var activeBot = bots[0]; activeBot.paused = false
        eventSnapshot.bots = [activeBot]
        var row = rows[0]
        row.agents = [AgentRow(id:"live",name:"worker",provider:"omp",activity:.working,rawState:"working",task:"latest question",tool:"",updatedAt:Date(timeIntervalSince1970:1),children:[])]
        row.activity = .working
        eventSnapshot.hosts = [HostSnapshot(name:"server",workspaces:[row],fetchedAt:Date(),error:nil,truncated:false)]
        let tracker = CompletionTracker()
        check(tracker.observe(eventSnapshot).isEmpty,"initial baseline never alerts")
        eventSnapshot.hosts[0].error = "offline"
        check(tracker.observe(eventSnapshot).isEmpty,"outage not completion")
        eventSnapshot.hosts[0].error = nil
        eventSnapshot.hosts[0].workspaces[0].agents[0].activity = .done
        eventSnapshot.hosts[0].workspaces[0].agents[0].updatedAt = Date(timeIntervalSince1970:2)
        eventSnapshot.hosts[0].workspaces[0].agents[0].reply = "finished result"
        eventSnapshot.hosts[0].workspaces[0].activity = .done
        let notices = tracker.observe(eventSnapshot)
        check(notices.count == 1,"working to done produces notification after outage")
        check(notices.first?.conversation.said == "finished result","completion contains result not soul")
        check(tracker.observe(eventSnapshot).isEmpty,"completion deduplicated")
        eventSnapshot.hosts[0].workspaces[0].agents[0].updatedAt = Date(timeIntervalSince1970:3)
        eventSnapshot.hosts[0].workspaces[0].agents[0].reply = "next result"
        check(tracker.observe(eventSnapshot).count == 1,"turn completed between polls detected by changed reply")
        let baseline = CompletionTracker()
        check(baseline.observe(eventSnapshot).isEmpty,"existing completed bot never auto opens on launch")
        check(AnalyticsParser.tokenTotal(["inputTokens":100,"outputTokens":20,"cachedInputTokens":60,"reasoningOutputTokens":10,"totalTokens":120],provider:"codexUsage") == 120,"cache/reasoning not counted twice")
        check(AnalyticsParser.tokenTotal(["inputTokens":100,"outputTokens":20,"cacheReadTokens":30,"cacheWriteTokens":10],provider:"claudeUsage") == 160,"Claude cache semantics")
        var stats = AnalyticsSnapshot()
        AnalyticsParser.append(["usage":[["provider":"codexUsage","scanState":["enabled":false],"summary":["totalTokens":0]]]],host:"local",to:&stats)
        check(stats.totalTokens == nil && stats.models.isEmpty,"uncollected data absent not zero")
        AnalyticsParser.append(["usage":[["provider":"codexUsage","scanState":["enabled":true,"lastScanCompletedAt":1000],"summary":["totalTokens":120],"models":[["key":"model","label":"model","totalTokens":120]]]]],host:"local",to:&stats)
        check(stats.totalTokens == 120 && stats.models.count == 1,"actual tokens and model rows")
        let taskStats = AnalyticsParser.task(["items":[["id":"x","state":"completed"],["id":"x","state":"completed"],["id":"y","state":"running"]]],bot:activeBot)
        check(taskStats.completed == 1 && taskStats.running == 1 && taskStats.total == 2,"task count deduplicated")
        let screen = CGRect(x:0,y:0,width:1440,height:900)
        var dock = EdgeDockState()
        dock.dragged(frame:CGRect(x:1110,y:300,width:320,height:440),screen:screen)
        check(dock.edge == .right && dock.hidden,"right edge proximity hides")
        dock.dragged(frame:CGRect(x:80,y:100,width:320,height:440),screen:screen)
        check(dock.edge == nil && !dock.hidden,"interior drag undocks")
        dock.dragged(frame:CGRect(x:12,y:100,width:320,height:440),screen:screen)
        check(dock.edge == .left && dock.hidden,"left edge proximity")
        dock.dragged(frame:CGRect(x:500,y:450,width:320,height:440),screen:screen)
        check(dock.edge == .top,"top edge")
        dock.dragged(frame:CGRect(x:500,y:10,width:320,height:440),screen:screen)
        check(dock.edge == .bottom,"bottom edge")
        let clock = Date(timeIntervalSince1970:100)
        dock.reveal(now:clock,completion:true)
        check(!dock.hidden && dock.hideAt == clock.addingTimeInterval(10),"completion reveals for 10s")
        check(!dock.tick(now:clock.addingTimeInterval(9.99)),"not hidden before 10s")
        check(dock.tick(now:clock.addingTimeInterval(10)) && dock.hidden,"hidden at 10s boundary")
        dock.reveal(now:clock,completion:true)
        dock.reveal(now:clock.addingTimeInterval(5),completion:true)
        check(!dock.tick(now:clock.addingTimeInterval(10)) && dock.tick(now:clock.addingTimeInterval(15)),"new completion resets deadline")
        dock.beginDrag()
        check(dock.edge == nil && dock.hideAt == nil && !dock.hidden,"drag cancels dock and stale deadline")
        dock.reveal(now:clock,completion:true)
        check(dock.hideAt != nil,"completion not docked also re-hides")
        var hoverDock = EdgeDockState()
        hoverDock.edge = .right
        hoverDock.reveal(now:clock,completion:true)
        hoverDock.setHover(true,now:clock.addingTimeInterval(2))
        check(hoverDock.hideAt == nil && hoverDock.autoHideArmed,"hover suspends but retains auto-hide intent")
        check(!hoverDock.tick(now:clock.addingTimeInterval(30)) && !hoverDock.hidden,"hover prevents expiry")
        hoverDock.reveal(now:clock.addingTimeInterval(40),completion:true)
        check(hoverDock.hideAt == nil,"new completion cannot hide while hovering")
        hoverDock.setHover(false,now:clock.addingTimeInterval(50))
        check(hoverDock.hideAt == clock.addingTimeInterval(60),"leave restarts full ten seconds")
        check(!hoverDock.tick(now:clock.addingTimeInterval(59.99)),"leave grace period")
        hoverDock.setInteraction(true,now:clock.addingTimeInterval(55))
        hoverDock.setHover(true,now:clock.addingTimeInterval(56))
        hoverDock.setInteraction(false,now:clock.addingTimeInterval(70))
        check(hoverDock.hideAt == nil,"editing ends while hover still protects")
        hoverDock.setHover(false,now:clock.addingTimeInterval(80))
        check(hoverDock.hideAt == clock.addingTimeInterval(90) && hoverDock.tick(now:clock.addingTimeInterval(90)),"both protections release then hide")
        hoverDock.setHover(true,now:clock); hoverDock.manualHide()
        check(hoverDock.hidden && !hoverDock.autoHideArmed && !hoverDock.hoverProtected,"explicit close still hides")
        var ordinaryDock = EdgeDockState()
        ordinaryDock.reveal(now:clock,completion:false)
        ordinaryDock.setHover(true,now:clock); ordinaryDock.setHover(false,now:clock)
        check(ordinaryDock.hideAt == nil,"ordinary undocked hover must not introduce auto-hide")
        let rightHandle = EdgeDockState.handleFrame(anchor:CGRect(x:1200,y:850,width:320,height:440),screen:screen,edge:.right)
        check(screen.contains(rightHandle) && rightHandle.width == 12 && rightHandle.height == 56,"handle remains on screen")
        let secondary = CGRect(x:-1920,y:-200,width:1920,height:1080)
        let fitted = EdgeDockState.fitted(frame:CGRect(x:-2100,y:800,width:440,height:600),screen:secondary,edge:.left)
        check(secondary.contains(fitted) && fitted.minX == -1920,"negative-coordinate monitor fit")
        var handleSnapshot = eventSnapshot
        handleSnapshot.completedAt = Date()
        handleSnapshot.hosts[0].workspaces[0].activity = .working
        check(HandleActivity.from(handleSnapshot) == .running,"running workspace animates handle")
        handleSnapshot.hosts[0].workspaces[0].activity = .attention
        handleSnapshot.hosts[0].workspaces[0].agents[0].activity = .done
        check(HandleActivity.from(handleSnapshot) == .waiting,"waiting handle separate tone")
        handleSnapshot.hosts[0].workspaces[0].activity = .done
        check(HandleActivity.from(handleSnapshot) == .idle,"settled handle static")
        handleSnapshot.hosts[0].error = "offline"
        handleSnapshot.hosts[0].workspaces[0].activity = .working
        check(HandleActivity.from(handleSnapshot) == .unknown,"stale running never animates")
        check(HandleActivity.running.isAnimated && !HandleActivity.idle.isAnimated,"animation eligibility")
        for size in HandleSize.allCases {
            for edge in DockEdge.allCases {
                let rect = EdgeDockState.handleFrame(anchor:CGRect(x:1200,y:850,width:320,height:440),screen:screen,edge:edge,size:size)
                check(screen.contains(rect),"size \(size.rawValue) at \(edge.rawValue) on screen")
                check((edge == .left || edge == .right) ? rect.width == size.thickness && rect.height == size.length : rect.height == size.thickness && rect.width == size.length,"size orientation")
            }
        }
        let tiny = CGRect(x:0,y:0,width:30,height:30)
        check(tiny.contains(EdgeDockState.handleFrame(anchor:tiny,screen:tiny,edge:.top,size:.large)),"large size constrained on small screen")
        let option = PromptOption(id:"a",label:"A")
        var question = PromptQuestion(id:"q1",question:"Choose",multiSelect:false,options:[option,PromptOption(id:"b",label:"B")])
        check(InteractionRules.valid([question],answers:[QuestionAnswer(questionId:"q1",optionIds:["a"])]),"single answer")
        check(!InteractionRules.valid([question],answers:[QuestionAnswer(questionId:"q1",optionIds:["a","b"])]),"single cannot select two")
        question.multiSelect = true
        check(InteractionRules.valid([question],answers:[QuestionAnswer(questionId:"q1",optionIds:["a","b"])]),"multi selection")
        check(!InteractionRules.valid([question],answers:[QuestionAnswer(questionId:"q1",optionIds:["unknown"])]),"invented option rejected")
        check(!InteractionRules.valid([question],answers:[QuestionAnswer(questionId:"q1",optionIds:["a","a"])]),"duplicate choice rejected")
        check(!InteractionRules.valid([question],answers:[QuestionAnswer(questionId:"wrong",optionIds:["a"])]),"question identity preserved")
        check(!InteractionRules.valid([question],answers:[QuestionAnswer(questionId:"q1",optionIds:[],other:"typed")]),"free text not invented")
        question.freeTextQuestionId = "q1"
        check(InteractionRules.valid([question],answers:[QuestionAnswer(questionId:"q1",optionIds:[],other:"typed")]),"offered free text")
        check(!InteractionRules.valid([question],answers:[QuestionAnswer(questionId:"q1",optionIds:[],other:String(repeating:"字",count:22000))]),"UTF8 answer bound")
        var targetSnapshot = eventSnapshot
        targetSnapshot.hosts[0].workspaces[0].agents[0].activity = .attention
        check(InteractionRules.targets(targetSnapshot).count == 1,"waiting target derived from exact agent")
        targetSnapshot.hosts[0].error = "offline"
        check(InteractionRules.targets(targetSnapshot).isEmpty,"offline target never writable")
        let target = InteractionTarget(host:"local",sessionId:"fixture",name:"fixture",workspace:"fixture")
        let session = InteractionSession(target:target,supported:true,epoch:"epoch",fence:2,canSend:true)
        let payload = InteractionBridge.payload(session:session,text:"typed reply")
        check((payload["target"] as? [String:Any])?["sessionId"] as? String == "fixture","send binds exact session")
        check(payload["fence"] as? Int == 2 && payload["operationId"] as? String != nil,"operation identity and authority")
        check(!String(describing:payload).contains("terminal send"),"no guessed terminal inputs")
        var historicalSnapshot = eventSnapshot
        historicalSnapshot.hosts[0].error = nil
        historicalSnapshot.hosts[0].workspaces[0].agents[0].replyNeeded = true
        historicalSnapshot.hosts[0].workspaces[0].agents[0].reply = "要不要继续？等你确认。"
        check(historicalSnapshot.botActivity(activeBot) != .attention,"historical text never marks bot as needs you")
        check(InteractionRules.targets(historicalSnapshot).isEmpty,"historical question not in current pending list")
        check(HandleActivity.from(historicalSnapshot) != .waiting,"historical text does not animate waiting handle")
        let ownerID = activeBot.id.components(separatedBy:":").last!
        let nowMS = Date().timeIntervalSince1970*1000
        var itemRow:[String:Any] = ["uid":"fixture-item","number":3,"owner":["botId":ownerID],"title":"Fixture needs you","status":"needs_you","chat":["id":"live"],"version":3,"lastEventId":"e35","lastActivityAt":nowMS,"question":["eventId":"e34","text":"Current context, not prior transcript","decisions":[["question":"Which step?","replies":[["label":"First option","recommended":true],["label":"Second option","recommended":false]]]]]]
        let currentItems = try NeedsYouParser.parse(["items":[itemRow]],bot:activeBot)
        check(currentItems.count == 1,"only authoritative needs_you item")
        check(currentItems[0].context == "Current context, not prior transcript","exact issue context shown")
        check(currentItems[0].decisions.first?.question == "Which step?" && currentItems[0].decisions.first?.replies.count == 2,"actual decision and options retained")
        historicalSnapshot.needsYou = currentItems
        check(historicalSnapshot.botActivity(activeBot) == .attention,"actual needs you item shows bot")
        check(HandleActivity.from(historicalSnapshot) == .waiting,"actual item marks handle waiting")
        itemRow["status"] = "done"
        check(try NeedsYouParser.parse(["items":[itemRow]],bot:activeBot).isEmpty,"closed historical item hidden")
        itemRow["status"] = "working"
        check(try NeedsYouParser.parse(["items":[itemRow]],bot:activeBot).isEmpty,"already replied item hidden")
        itemRow["status"] = "needs_you"; itemRow["snoozedUntil"] = nowMS+60000
        check(try NeedsYouParser.parse(["items":[itemRow]],bot:activeBot).isEmpty,"snoozed needs you excluded")
        itemRow["snoozedUntil"] = NSNull(); itemRow["lastActivityAt"] = nowMS-6*86400000
        check(try NeedsYouParser.parse(["items":[itemRow]],bot:activeBot).isEmpty,"stale needs you excluded")
        let compatibleSession = InteractionSession(target:target,supported:true,epoch:"compat",fence:1,canSend:true,waitingKey:"hash",compatibility:"agent-send")
        let compatiblePayload = InteractionBridge.payload(session:compatibleSession,text:"fixture reply")
        check(compatiblePayload["requestId"] is String && compatiblePayload["compatibility"] as? String == "agent-send","compatible submit has stable receipt id")
        if CommandLine.arguments.count > 1 {
            let client = CLIClient(executable:CommandLine.arguments[1],timeout:1.5)
            do { _ = try client.call(["bot","create"]); check(false,"read-only allowlist") }
            catch { check(error.localizedDescription.contains("非只读"),"read-only rejection") }
            let environments = try client.call(["environment","list"])
            check(environments["environments"] is [Any],"local environment discovery excludes --environment")
            let big = try client.call(["worktree","ps","--limit","200"])
            check((big["payload"] as? String)?.count == 180000,"large stdout pipe drained")
            let start = Date()
            do { _ = try client.call(["status"]); check(false,"timeout") }
            catch { check(error.localizedDescription.contains("超时"),"process timeout bounded") }
            check(Date().timeIntervalSince(start) < 3,"timeout kills owned process")
        }
        print("PASS: \(assertions) assertions")
    }
}
