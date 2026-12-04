import Foundation

struct BotNeedsReply: Codable, Identifiable {
    struct Reply: Codable { var label:String; var detail:String?; var recommended:Bool? }
    struct Decision: Codable { var question:String; var replies:[Reply]; var multi:Bool? }
    var host:String; var botId:String; var botName:String; var uid:String; var number:Int
    var title:String; var context:String; var questionEventId:String?
    var decisions:[Decision]; var chatId:String; var version:Int; var lastEventId:String
    var lastActivityAt:Date?
    var id:String { host + ":item:" + uid }
    var changeKey:String { id + ":" + (questionEventId ?? lastEventId) + ":" + String(version) }
}

enum NeedsYouParser {
    // Authoritative current item state, never natural-language guesses from
    // old chat replies. These are Bot items, not provider permission prompts.
    static func parse(_ r:[String:Any],bot:BotRow,now:Date = Date(),staleDays:Int? = 5) throws -> [BotNeedsReply] {
        guard let rows = r["items"] as? [[String:Any]] else { throw AdapterError(message:"缺少需要你事项列表") }
        var seen = Set<String>(); var result:[BotNeedsReply] = []
        let nowMS = now.timeIntervalSince1970 * 1000
        for row in rows {
            guard row["status"] as? String == "needs_you",row["closedAt"] == nil || row["closedAt"] is NSNull,
                  let uid = row["uid"] as? String,!uid.isEmpty,seen.insert(uid).inserted,
                  let owner = row["owner"] as? [String:Any],owner["botId"] as? String == bot.id.components(separatedBy:":").last else { continue }
            let snooze = (row["snoozedUntil"] as? NSNumber)?.doubleValue
            if let snooze,snooze > nowMS { continue }
            let activity = (row["lastActivityAt"] as? NSNumber)?.doubleValue ?? 0
            let at = max(activity,(snooze ?? 0) <= nowMS ? snooze ?? 0 : 0)
            if let staleDays,nowMS-at >= Double(staleDays)*86400000 { continue }
            let q = row["question"] as? [String:Any]
            let ds = q?["decisions"] as? [[String:Any]] ?? []
            let decisions = try JSONDecoder().decode([BotNeedsReply.Decision].self,from:JSONSerialization.data(withJSONObject:ds))
            result.append(BotNeedsReply(host:bot.host,botId:bot.id,botName:bot.name,uid:uid,
                number:(row["number"] as? NSNumber)?.intValue ?? 0,title:row["title"] as? String ?? "事项",
                context:q?["text"] as? String ?? row["description"] as? String ?? "",
                questionEventId:q?["eventId"] as? String,decisions:decisions,
                chatId:(row["chat"] as? [String:Any])?["id"] as? String ?? "",
                version:(row["version"] as? NSNumber)?.intValue ?? 0,
                lastEventId:row["lastEventId"] as? String ?? "",
                lastActivityAt:activity > 0 ? Date(timeIntervalSince1970:activity/1000) : nil))
        }
        return result.sorted { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }
    }
}
