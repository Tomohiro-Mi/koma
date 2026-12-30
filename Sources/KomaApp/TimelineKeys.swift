import AppKit
import SwiftUI
import KomaCore

struct TimelineCommand:Identifiable,Hashable {
    let id:String
    let label:String
    let section:String
    init(_ id:String,_ label:String,_ section:String) { self.id = id;self.label = label;self.section = section }
    static let sections = ["再生","移動","区間","編集","表示"]+EditTool.Area.allCases.map(\.rawValue)
    static let builtIn:[TimelineCommand] = [
        .init("toggle","再生と停止","再生"),.init("pause","停止","再生"),.init("play","通常再生","再生"),
        .init("back","巻き戻し・加速","再生"),.init("forward","順再生・加速","再生"),
        .init("slowBack","半速で逆方向","再生"),.init("slowForward","半速で再生","再生"),
        .init("loop","繰り返し","再生"),.init("around","前後 2 秒を試写","再生"),.init("range","指定区間を試写","再生"),
        .init("prev","1 コマ戻る","移動"),.init("next","1 コマ進む","移動"),
        .init("prev10","10 コマ戻る","移動"),.init("next10","10 コマ進む","移動"),
        .init("prevSec","1 秒戻る","移動"),.init("nextSec","1 秒進む","移動"),
        .init("first","先頭へ","移動"),.init("last","末尾へ","移動"),
        .init("prevCut","前の境界へ","移動"),.init("nextCut","次の境界へ","移動"),
        .init("prevMark","前のマーカーへ","移動"),.init("nextMark","次のマーカーへ","移動"),
        .init("in","インを打つ","区間"),.init("out","アウトを打つ","区間"),
        .init("clip","クリップ全体を指定","区間"),.init("clear","区間を解除","区間"),
        .init("toIn","インへ移動","区間"),.init("toOut","アウトへ移動","区間"),
        .init("lift","指定区間を空ける","区間"),.init("extract","指定区間を詰める","区間"),
        .init("marker","マーカーを増減","区間"),.init("chapter","章を追加","区間"),
        .init("split","分割","編集"),.init("blade","すべて分割","編集"),
        .init("head","手前を切り詰める","編集"),.init("tail","後ろを切り詰める","編集"),
        .init("remove","削除","編集"),.init("rippleDelete","削除して詰める","編集"),
        .init("enabled","クリップの有効・無効","編集"),.init("mute","クリップの消音","編集"),
        .init("markMain","再生位置のメインを選択","編集"),.init("ahead","以降を選択","編集"),.init("behind","以前を選択","編集"),
        .init("rollBack","境界を 1 コマ前へ","編集"),.init("rollNext","境界を 1 コマ後ろへ","編集"),
        .init("nudgeL","選択を 1 コマ前へ","編集"),.init("nudgeR","選択を 1 コマ後ろへ","編集"),
        .init("nudgeL10","選択を 10 コマ前へ","編集"),.init("nudgeR10","選択を 10 コマ後ろへ","編集"),
        .init("slipL","素材を 1 コマ前へ","編集"),.init("slipR","素材を 1 コマ後ろへ","編集"),
        .init("slipL10","素材を 10 コマ前へ","編集"),.init("slipR10","素材を 10 コマ後ろへ","編集"),
        .init("match","元のフレームを表示","編集"),.init("freeze","1 コマ静止","編集"),
        .init("snap","吸着の切り替え","編集"),.init("fit","全体を表示","表示"),
        .init("monitor","スコープ","表示"),.init("search","台本と一覧","表示"),
        .init("mixer","ミキサー","表示"),.init("tools","制作ツールを検索","表示")
    ]
    static var all:[Self] {
        builtIn+EditTool.allCases.map { TimelineCommand("tool."+$0.rawValue,$0.info.title,$0.info.area.rawValue) }
    }
}

struct TimelineKeymap:Codable,Equatable {
    var version = 1
    var assignments:[String:String] = [:]
    static let rows = [
        ["1","2","3","4","5","6","7","8","9","0","-","="],
        ["q","w","e","r","t","y","u","i","o","p","[","]"],
        ["a","s","d","f","g","h","j","k","l",";","'"],
        ["z","x","c","v","b","n","m",",",".","/"],
        ["space","home","end","delete","←","↑","↓","→"]
    ]
    static let modifiers = ["","⇧","⌥","⌥⇧"]
    static func pretty(_ token:String) -> String {
        token.replacingOccurrences(of:"space",with:"Space").replacingOccurrences(of:"delete",with:"⌫").uppercased()
    }
    static func key(for event:NSEvent) -> String? {
        let m = event.modifierFlags
        if !m.isDisjoint(with:[.command,.control]) { return nil }
        let mods = (m.contains(.option) ? "⌥":"")+(m.contains(.shift) ? "⇧":"")
        let key:String
        switch event.keyCode {
        case 49:key = "space"
        case 51,117:key = "delete"
        case 123:key = "←"
        case 124:key = "→"
        case 125:key = "↓"
        case 126:key = "↑"
        case 115:key = "home"
        case 119:key = "end"
        default:
            guard let text = event.charactersIgnoringModifiers?.lowercased(),text.count == 1 else { return nil }
            let shifted = Array("!@#$%^&*()_+{}:\"<>?")
            let bare = Array("1234567890-=[];',./")
            if m.contains(.shift),let ch = text.first,let i = shifted.firstIndex(of:ch) { key = String(bare[i]) }
            else { key = text }
        }
        return mods+key
    }
    static let standard = Self(assignments:[
        "space":"toggle","delete":"remove","⇧delete":"rippleDelete","←":"prev","→":"next","⇧←":"prev10","⇧→":"next10",
        "↑":"prevCut","↓":"nextCut","⇧↑":"prevMark","⇧↓":"nextMark","home":"first","end":"last",
        "i":"in","o":"out","x":"clip","⌥x":"clear","⇧i":"toIn","⇧o":"toOut","⌥i":"toIn","⌥o":"toOut",
        "b":"split","⇧b":"blade","q":"head","w":"tail","m":"marker","⇧m":"chapter","n":"snap",
        "j":"back","k":"pause","l":"forward","⇧j":"slowBack","⇧l":"slowForward","⇧k":"around","⇧space":"range",
        ",":"nudgeL",".":"nudgeR","⇧,":"nudgeL10","⇧.":"nudgeR10","⇧z":"fit",
        "⌥←":"slipL","⌥→":"slipR","⌥⇧←":"slipL10","⌥⇧→":"slipR10",
        "⌥[":"rollBack","⌥]":"rollNext","t":"tool.trim","f":"match","a":"ahead","⇧a":"behind","v":"enabled",
        "d":"markMain","/":"tools","⇧v":"mute","⇧r":"loop","⌥j":"prevSec","⌥l":"nextSec"
    ])
    enum Preset:String,CaseIterable {
        case main = "標準",classic = "従来の Koma",left = "左手でカット",sound = "音を整える",motion = "モーション"
        var map:TimelineKeymap {
            var value = TimelineKeymap.standard
            let add:[String:String]
            switch self {
            case .main:add = [:]
            case .classic:
                for key in ["⇧↑","⇧↓","⌥x","⇧i","⇧o","⌥i","⌥o","⇧m","⇧j","⇧l","⇧k","⇧space","t","f","a","⇧a","v","d","/","⇧v","⇧r","⌥j","⌥l"] { value.assignments[key] = nil }
                add = ["j":"prevSec","l":"play"]
            case .left:add = ["a":"back","s":"pause","d":"forward","e":"split","f":"rippleDelete","r":"in","t":"out","z":"prev","x":"next","c":"around","g":"markMain"]
            case .sound:add = ["1":"tool.patch","2":"tool.rides","3":"tool.spectrum","4":"tool.units","5":"tool.midi","6":"tool.arrange","s":"mixer","r":"range","a":"around","h":"tool.wave"]
            case .motion:add = ["1":"tool.layers","2":"tool.mask","3":"tool.stage","4":"tool.vectors","5":"tool.typography","6":"tool.retime","7":"tool.grade","8":"tool.roto","p":"around"]
            }
            value.assignments.merge(add,uniquingKeysWith:{ _,new in new });return value
        }
    }
    func validate() throws {
        let commands = Set(TimelineCommand.all.map(\.id)),keys = Set(Self.rows.flatMap { $0 }.flatMap { k in Self.modifiers.map { $0+k } })
        guard version == 1,assignments.allSatisfy({ keys.contains($0.key) && commands.contains($0.value) }) else {
            throw StudioError("このバージョンの Koma では使えないキーか操作が含まれています。")
        }
    }
    func encoded() throws -> Data {
        try validate()
        let e = JSONEncoder();e.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return try e.encode(self)
    }
    static func parse(_ data:Data) throws -> Self {
        guard data.count < 100000 else { throw StudioError("ショートカット設定のファイルが大きすぎます。") }
        let value = try JSONDecoder().decode(Self.self,from:data)
        try value.validate();return value
    }
    static func load() -> Self {
        if ProcessInfo.processInfo.environment["KOMA_DRIVE"] != nil { return .standard }
        guard let data = UserDefaults.standard.data(forKey:"timeline.keys.v1") else { return .standard }
        return (try? parse(data)) ?? .standard
    }
}

@MainActor extension Editor {
    func executeTimelineKey(_ event:NSEvent) -> Bool {
        guard let token = TimelineKeymap.key(for:event),let command = keymap.assignments[token] else { return false }
        if event.isARepeat && !command.hasPrefix("nudge") && !command.hasPrefix("slip") &&
            !command.hasPrefix("roll") && !command.hasPrefix("prev") && !command.hasPrefix("next") { return true }
        return execute(command)
    }
    /// 名前で操作を実行する。キーボードと iPad のコントローラが使う。
    @discardableResult func execute(_ command:String) -> Bool {
        if command.hasPrefix("tool."),let tool = EditTool(rawValue:String(command.dropFirst(5))) {
            tools(tool);return true
        }
        let p = project,f = playhead
        func go(_ frame:Int) { playback.pause();playback.seek(frame.clamped(to:0...max(0,p.duration-1))) }
        switch command {
        case "toggle":playback.toggle()
        case "play":playback.play()
        case "pause":playback.pause()
        case "back","forward","slowBack","slowForward":
            let sign:Float = (command == "back" || command == "slowBack") ? -1:1
            let rate = command.hasPrefix("slow") ? 0.5:(playback.shuttle*sign > 0 ? min(16,max(1,2*abs(playback.shuttle))):1)
            playback.transport(rate*sign)
        case "loop":playback.isLooping.toggle()
        case "around":playback.audition(max(0,f-p.fps*2)..<min(p.duration,f+p.fps*2))
        case "range":if let r = cutRange { playback.audition(r) } else { playback.toggle() }
        case "prev":go(f-1)
        case "next":go(f+1)
        case "prev10":go(f-10)
        case "next10":go(f+10)
        case "prevSec":go(f-p.fps.base)
        case "nextSec":go(f+p.fps.base)
        case "first":go(0)
        case "last":go(p.duration-1)
        case "prevCut":jumpCut(-1)
        case "nextCut":jumpCut(1)
        case "prevMark":go(p.markers.lazy.filter { $0.frame < f }.map(\.frame).max() ?? 0)
        case "nextMark":go(p.markers.lazy.filter { $0.frame > f }.map(\.frame).min() ?? max(0,p.duration-1))
        case "in":markIn()
        case "out":markOut()
        case "clip":markClip()
        case "clear":clearRange()
        case "toIn":if let r = cutRange { go(r.lowerBound) }
        case "toOut":if let r = cutRange { go(r.upperBound-1) }
        case "lift","extract":if let r = cutRange { removeTime(r,ripple:command == "extract") }
        case "marker":toggleMarker()
        case "chapter":
            edit("章を追加") { p in
                if let i = p.markers.firstIndex(where:{ $0.frame == f && $0.kind == .chapter }) { p.markers.remove(at:i) }
                else { p.markers.append(Marker(frame:f,kind:.chapter,name:"第 \(p.markers.filter { $0.kind == .chapter }.count+1) 章"));p.markers.sort { $0.frame < $1.frame } }
            }
        case "split","blade":split(all:command == "blade")
        case "head":trimToPlayhead(.leading)
        case "tail":trimToPlayhead(.trailing)
        case "remove","rippleDelete":deleteSelection(ripple:command == "rippleDelete")
        case "enabled","mute":
            let ids = selection
            edit("クリップの切り替え") { p in
                for i in p.tracks.indices where !p.tracks[i].isLocked {
                    for k in p.tracks[i].clips.indices where ids.contains(p.tracks[i].clips[k].id) {
                        if command == "enabled" { p.tracks[i].clips[k].isEnabled.toggle() }
                        else { p.tracks[i].clips[k].audio.isMuted.toggle() }
                    }
                }
            }
        case "markMain":if let c = p.mainTrack?.clip(at:f) { selection = p.expandingGroups([c.id]) }
        case "ahead","behind":
            selection = Set(p.tracks.filter { !$0.isLocked }.flatMap(\.clips).filter { command == "ahead" ? $0.end > f:$0.start <= f }.map(\.id))
        case "rollBack","rollNext":rollBoundary(command == "rollBack" ? -1:1)
        case "nudgeL","nudgeR","nudgeL10","nudgeR10":nudge((command.contains("L") ? -1:1)*(command.hasSuffix("10") ? 10:1))
        case "slipL","slipR","slipL10","slipR10":
            guard let c = single else { return false }
            let d = (command.contains("L") ? -1.0:1.0)*(command.hasSuffix("10") ? 10.0:1.0)/Double(p.fps)
            edit("使う場面",merging:true) { $0.slip(c.id,by:d) }
        case "match":matchFrame()
        case "freeze":freeze()
        case "snap":isSnapping.toggle()
        case "fit":NotificationCenter.default.post(name:.fitTimeline,object:nil)
        case "monitor":openScopes()
        case "search":showIndex()
        case "mixer":showMixer.toggle()
        case "tools":tools()
        default:return false
        }
        return true
    }
}
