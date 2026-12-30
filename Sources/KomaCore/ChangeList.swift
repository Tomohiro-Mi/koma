import Foundation

/// 前の版からの変更を、音響・VFX の担当がそのまま直せる形で並べる。
/// 作品のコマ番号ではなく「どの素材のどのコマか」で突き合わせるので、途中の挿入や入れ替えにも追従する。
public struct ChangeList:Equatable,Sendable {
    public enum Kind:String,Sendable { case keep = "そのまま",move = "移動",insert = "挿入",delete = "削除" }
    public struct Event:Equatable,Sendable,Identifiable {
        public var id = UUID()
        public let kind:Kind
        /// 前の版での位置。挿入では nil。
        public let old:Range<Int>?
        public let new:Range<Int>?
        public let name:String
        public var count:Int { (new ?? old)?.count ?? 0 }
        /// 後ろへずれたコマ数
        public var shift:Int { guard let old,let new else { return 0 };return new.lowerBound-old.lowerBound }
        public static func == (a:Self,b:Self) -> Bool { a.kind == b.kind && a.old == b.old && a.new == b.new && a.name == b.name }
    }
    /// カット単位の頭と尻の増減（VFX のハンドル確認用）
    public struct Trim:Equatable,Sendable,Identifiable {
        public let id:UUID
        public let name:String
        public let start:Int
        public let head:Int
        public let tail:Int
        public let old:Int
        public let new:Int
    }
    public let fps:FrameRate
    public let oldOffset:Int
    public let newOffset:Int
    public let events:[Event]
    public let trims:[Trim]
    public let oldDuration:Int
    public let newDuration:Int
    public var changed:[Event] { events.filter { $0.kind != .keep } }

    private struct Piece { let clip:UUID;let key:String;let name:String;let record:Range<Int>;let source:Int;let rate:Double }
    private static func pieces(_ clips:[Clip],_ p:Project) -> [Piece] {
        clips.filter { $0.isEnabled && $0.duration > 0 }.sorted { $0.start < $1.start }.map { c in
            var key = "clip:"+c.id.uuidString,name = c.name
            switch c.content {
            case .media(let id):
                key = "media:"+(p.media(id)?.path ?? id.uuidString);name = p.media(id)?.name ?? name
            case .sequence(let id):key = "sequence:"+id.uuidString
            default:break
            }
            // 変速や逆再生のカットは、同じ設定のときだけ同じ絵とみなす
            let plain = !c.isReversed && !c.isFrozen && !c.hasTimeCurve && c.speed == 1
            if !plain { key += ":\(c.speed):\(c.isReversed):\(c.isFrozen):\(c.id)" }
            let source = Int((c.sourceStart*Double(p.fps)).rounded())
            return Piece(clip:c.id,key:key,name:name.isEmpty ? "（名称なし）" : name,record:c.range,source:source,rate:1)
        }
    }

    public static func compare(_ old:Project,_ new:Project) throws -> ChangeList {
        guard old.fps == new.fps else { throw StudioError("前の版と今の版のフレームレートが違います。") }
        let a = pieces(old.mainTrack?.clips ?? [],old),b = pieces(new.mainTrack?.clips ?? [],new)
        guard !a.isEmpty || !b.isEmpty else { throw StudioError("比べるカットがありません。") }
        let table = Dictionary(grouping:a.indices,by:{ a[$0].key })
        // 今の版のコマ区間 → 前の版のコマ区間
        var links = [(new:Range<Int>,old:Range<Int>?,name:String)]()
        var used = [Range<Int>](),expected = 0
        func taken(_ r:Range<Int>) -> Bool { used.contains { $0.overlaps(r) } }
        for n in b {
            // 同じ素材の重なりを候補にし、直前とのずれが同じもの、次に長いもの、次に近いものを選ぶ
            var rest = [n.record]
            while let span = rest.popLast() {
                var best:(new:Range<Int>,old:Range<Int>,rank:(Int,Int,Int))?
                for i in table[n.key] ?? [] {
                    let o = a[i],from = n.source+span.lowerBound-n.record.lowerBound
                    let lo = max(from,o.source),hi = min(from+span.count,o.source+o.record.count)
                    guard hi > lo else { continue }
                    let was = (o.record.lowerBound+lo-o.source)..<(o.record.lowerBound+hi-o.source)
                    guard !taken(was) else { continue }
                    let now = (span.lowerBound+lo-from)..<(span.lowerBound+hi-from)
                    let rank = (now.lowerBound-was.lowerBound == expected ? 1 : 0,was.count,-abs(now.lowerBound-was.lowerBound))
                    if best == nil || rank > best!.rank { best = (now,was,rank) }
                }
                guard let hit = best else { links.append((span,nil,n.name));continue }
                links.append((hit.new,hit.old,n.name));used.append(hit.old);expected = hit.new.lowerBound-hit.old.lowerBound
                if span.lowerBound < hit.new.lowerBound { rest.append(span.lowerBound..<hit.new.lowerBound) }
                if hit.new.upperBound < span.upperBound { rest.append(hit.new.upperBound..<span.upperBound) }
            }
        }
        links.sort { $0.new.lowerBound < $1.new.lowerBound }
        // 前の版で使われなくなったコマ
        var gone = [(Range<Int>,String)]()
        for o in a {
            var cursor = o.record.lowerBound
            for u in used.filter({ $0.overlaps(o.record) }).sorted(by:{ $0.lowerBound < $1.lowerBound }) {
                if u.lowerBound > cursor { gone.append((cursor..<u.lowerBound,o.name)) }
                cursor = max(cursor,u.upperBound)
            }
            if cursor < o.record.upperBound { gone.append((cursor..<o.record.upperBound,o.name)) }
        }
        var events = [Event](),shift = 0,position = 0
        func push(_ kind:Kind,_ old:Range<Int>?,_ new:Range<Int>?,_ name:String) {
            if let last = events.last,last.kind == kind,kind == .keep || kind == .move,
               let lo = last.old,let ln = last.new,let old,let new,lo.upperBound == old.lowerBound,ln.upperBound == new.lowerBound {
                events[events.count-1] = Event(kind:kind,old:lo.lowerBound..<old.upperBound,new:ln.lowerBound..<new.upperBound,name:last.name == name || last.name.hasSuffix("ほか") ? last.name : last.name+" ほか")
            } else { events.append(Event(kind:kind,old:old,new:new,name:name)) }
        }
        gone.sort { $0.0.lowerBound < $1.0.lowerBound }
        for l in links {
            guard let old = l.old else { push(.insert,nil,l.new,l.name);shift += l.new.count;continue }
            while let g = gone.first,g.0.lowerBound < old.lowerBound,old.lowerBound >= position { push(.delete,g.0,nil,g.1);shift -= g.0.count;gone.removeFirst() }
            // 前後の挿入・削除で説明できるずれは「そのまま」、それを超えるずれだけが入れ替え
            let moved = old.lowerBound < position || l.new.lowerBound-old.lowerBound != shift
            push(moved ? .move : .keep,old,l.new,l.name)
            if moved { shift = l.new.lowerBound-old.lowerBound }
            position = max(position,old.upperBound)
        }
        for g in gone { push(.delete,g.0,nil,g.1) }

        let byID = Dictionary(a.map { ($0.clip,$0) },uniquingKeysWith:{ x,_ in x })
        var pool = Dictionary(grouping:a,by:\.key)
        let trims = b.compactMap { n -> Trim? in
            guard let o = byID[n.clip].flatMap({ $0.key == n.key ? $0 : nil }) ?? pool[n.key]?.first(where:{ $0.source < n.source+n.record.count && n.source < $0.source+$0.record.count }) else { return nil }
            pool[n.key]?.removeAll { $0.clip == o.clip }
            let head = o.source-n.source,tail = (n.source+n.record.count)-(o.source+o.record.count)
            return head == 0 && tail == 0 ? nil : Trim(id:n.clip,name:n.name,start:n.record.lowerBound,head:head,tail:tail,old:o.record.count,new:n.record.count)
        }
        return ChangeList(fps:new.fps,oldOffset:old.settings.timecodeOffset ?? 0,newOffset:new.settings.timecodeOffset ?? 0,
                          events:events,trims:trims,oldDuration:old.duration,newDuration:new.duration)
    }

    /// 35 mm・4 パーフォレーションの長さ。1 フィートは 16 コマ。
    public static func feet(_ frames:Int) -> String { (frames < 0 ? "-" : "")+String(format:"%d+%02d",abs(frames)/16,abs(frames)%16) }
    public func code(_ f:Int,old:Bool) -> String { Timecode.smpte(f+(old ? oldOffset : newOffset),fps:fps) }

    public var csv:String {
        func q(_ s:String) -> String { "\""+s.replacingOccurrences(of:"\"",with:"\"\"")+"\"" }
        var rows = ["番号,種類,前の版 IN,前の版 OUT,今の版 IN,今の版 OUT,コマ数,フィート+コマ,ずれ（コマ）,名前"]
        for (i,e) in events.enumerated() {
            let old = e.old.map { [code($0.lowerBound,old:true),code($0.upperBound,old:true)] } ?? ["",""]
            let new = e.new.map { [code($0.lowerBound,old:false),code($0.upperBound,old:false)] } ?? ["",""]
            rows.append((["\(i+1)",e.kind.rawValue]+old+new+["\(e.count)",Self.feet(e.count),e.old != nil && e.new != nil ? "\(e.shift)" : "",q(e.name)]).joined(separator:","))
        }
        if !trims.isEmpty {
            rows += ["","カットの伸び縮み","今の版 IN,頭の増減,尻の増減,前の長さ,今の長さ,名前"]
            rows += trims.map { "\(code($0.start,old:false)),\($0.head),\($0.tail),\($0.old),\($0.new),\(q($0.name))" }
        }
        return "\u{FEFF}"+rows.joined(separator:"\r\n")+"\r\n"
    }
    /// 前の版の完パケを素材、今の版を記録側にした CMX 3600。前の版に合わせた音をこの順に並べ直せる。
    public func edl(title:String) -> String {
        var out = "TITLE: \(title.replacingOccurrences(of:"\n",with:" "))\nFCM: NON-DROP FRAME\n\n",n = 0
        for e in events {
            guard let new = e.new else { continue }
            n += 1
            func t(_ f:Int,_ old:Bool) -> String { Timecode.smpte(f+(old ? oldOffset : newOffset),fps:fps,drop:false) }
            let source = e.old ?? 0..<new.count
            let reel = e.old == nil ? "NEW     " : "OLDCUT  "
            let a = e.old == nil ? Timecode.smpte(source.lowerBound,fps:fps,drop:false) : t(source.lowerBound,true)
            let b = e.old == nil ? Timecode.smpte(source.upperBound,fps:fps,drop:false) : t(source.upperBound,true)
            out += String(format:"%03d",n)+"  \(reel) AA/V  C        \(a) \(b) \(t(new.lowerBound,false)) \(t(new.upperBound,false))\n"
            out += "* FROM CLIP NAME: \(e.name.replacingOccurrences(of:"\n",with:" "))\n* \(e.kind == .insert ? "INSERT" : e.kind == .move ? "MOVE" : "KEEP") \(e.count)\n"
        }
        return out
    }
}
