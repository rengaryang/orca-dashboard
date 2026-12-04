import Foundation
import CoreGraphics

// Pure geometry and clock state: tested without changing any user desktop or Bot.
enum HandleActivity: String {
    case running, waiting, idle, unknown
    static func from(_ snapshot: DashboardSnapshot) -> HandleActivity {
        let live = snapshot.hosts.filter(\.reachable).flatMap(\.workspaces)
        // Include normal workspaces and nested agents, not only bot Home sessions.
        if live.contains(where: { $0.activity == .working || $0.allAgents.contains(where: { $0.activity == .working }) }) { return .running }
        if !snapshot.needsYou.isEmpty || live.contains(where: { $0.activity == .attention || $0.allAgents.contains(where: { $0.activity == .attention }) }) { return .waiting }
        if snapshot.completedAt == nil || snapshot.runtimeError != nil || snapshot.hosts.contains(where: { !$0.reachable }) { return .unknown }
        return .idle
    }
    var isAnimated: Bool { self == .running || self == .waiting }
    var caption: String {
        switch self { case .running: return "有任务执行中"; case .waiting: return "有任务等待输入"; case .idle: return "暂无执行任务"; case .unknown: return "状态未完全同步" }
    }
}
enum HandleSize: String, CaseIterable {
    case small, standard, large
    var title: String { switch self { case .small: return "小"; case .standard: return "标准"; case .large: return "大" } }
    var thickness: CGFloat { switch self { case .small: return 8; case .standard: return 12; case .large: return 18 } }
    var length: CGFloat { switch self { case .small: return 40; case .standard: return 56; case .large: return 80 } }
    var menuTitle: String { title + "（\(Int(thickness)) × \(Int(length)) pt）" }
}
enum DockEdge: String, CaseIterable { case left, right, top, bottom }
struct EdgeDockState {
    var edge: DockEdge?
    var anchorFrame: CGRect?
    var hidden = false
    var hideAt: Date?
    private(set) var autoHideArmed = false
    private(set) var hoverProtected = false
    private(set) var interactionProtected = false
    mutating func setHover(_ hovering: Bool,now:Date) {
        guard hoverProtected != hovering else { return }
        hoverProtected = hovering; reconcileProtection(now:now)
    }
    mutating func setInteraction(_ editing: Bool,now:Date) {
        guard interactionProtected != editing else { return }
        interactionProtected = editing; reconcileProtection(now:now)
    }
    private mutating func reconcileProtection(now:Date) {
        guard autoHideArmed,!hidden else { return }
        hideAt = hoverProtected || interactionProtected ? nil : now.addingTimeInterval(Self.popupSeconds)
    }
    static let threshold: CGFloat = 20
    static let popupSeconds: TimeInterval = 10
    static func nearestEdge(frame: CGRect,screen: CGRect,onlyNear: Bool) -> DockEdge? {
        let distances: [(DockEdge,CGFloat)] = [(.left,abs(frame.minX-screen.minX)),(.right,abs(screen.maxX-frame.maxX)),(.top,abs(screen.maxY-frame.maxY)),(.bottom,abs(frame.minY-screen.minY))]
        guard let best = distances.min(by: { $0.1 < $1.1 }), !onlyNear || best.1 <= threshold else { return nil }
        return best.0
    }
    static func fitted(frame: CGRect,screen: CGRect,edge: DockEdge?) -> CGRect {
        let width = min(frame.width,screen.width),height = min(frame.height,screen.height)
        var x = min(max(frame.minX,screen.minX),screen.maxX-width)
        var y = min(max(frame.minY,screen.minY),screen.maxY-height)
        switch edge { case .left: x = screen.minX; case .right: x = screen.maxX-width; case .top: y = screen.maxY-height; case .bottom: y = screen.minY; case nil: break }
        return CGRect(x:x,y:y,width:width,height:height)
    }
    static func handleFrame(anchor: CGRect,screen: CGRect,edge: DockEdge,size: HandleSize = .standard) -> CGRect {
        let frame = fitted(frame:anchor,screen:screen,edge:edge)
        let vertical = edge == .left || edge == .right
        let length = min(size.length,vertical ? screen.height : screen.width)
        let thickness = min(size.thickness,vertical ? screen.width : screen.height)
        let x = min(max(frame.midX-length/2,screen.minX),screen.maxX-length)
        let y = min(max(frame.midY-length/2,screen.minY),screen.maxY-length)
        switch edge {
        case .left: return CGRect(x:screen.minX,y:y,width:thickness,height:length)
        case .right: return CGRect(x:screen.maxX-thickness,y:y,width:thickness,height:length)
        case .top: return CGRect(x:x,y:screen.maxY-thickness,width:length,height:thickness)
        case .bottom: return CGRect(x:x,y:screen.minY,width:length,height:thickness)
        }
    }
    mutating func dragged(frame: CGRect,screen: CGRect) {
        edge = Self.nearestEdge(frame:frame,screen:screen,onlyNear:true)
        anchorFrame = Self.fitted(frame:frame,screen:screen,edge:edge)
        hidden = edge != nil; hideAt = nil; autoHideArmed = false
    }
    mutating func reveal(now: Date,completion: Bool) {
        hidden = false
        autoHideArmed = completion || edge != nil
        hideAt = autoHideArmed && !hoverProtected && !interactionProtected ? now.addingTimeInterval(Self.popupSeconds) : nil
    }
    mutating func tick(now: Date) -> Bool {
        guard !hidden,!hoverProtected,!interactionProtected,let at = hideAt, now >= at else { return false }
        hidden = true; hideAt = nil; autoHideArmed = false; return true
    }
    mutating func beginDrag() { edge = nil; hidden = false; hideAt = nil; autoHideArmed = false }
    mutating func manualHide() { hidden = true; hideAt = nil; autoHideArmed = false; hoverProtected = false }
}
