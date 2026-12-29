import Accelerate
import Foundation

/// 似ているかどうかと、どれがよく撮れているかを決めるための手がかり
public struct PhotoTraits: Sendable {
    /// 絵の特徴（長さ 1 にそろえたもの）
    public var print: [Float]
    /// ピントの合い具合
    public var sharpness: Double
    /// 顔の写りのよさ（0…1）。顔がなければ nil。
    public var face: Double?
    public init(print: [Float], sharpness: Double, face: Double? = nil) { self.print = print; self.sharpness = sharpness; self.face = face }

    public func distance(_ o: PhotoTraits) -> Double {
        guard print.count == o.print.count, !print.isEmpty else { return .infinity }
        return Double(vDSP.distanceSquared(print, o.print)).squareRoot()
    }
}

/// 続けて撮った写真や重複を1組にまとめ、いちばんよい1枚を代表にする
public enum PhotoStacks {
    /// 撮った時刻が近いほど、ゆるく見る。返り値はその間隔で「似ている」とみなす距離の上限。
    static func limit(gap: Double) -> Double {
        switch gap {
        case ..<20: 0.52
        case ..<120: 0.42
        case ..<900: 0.32
        default: 0.16   // 時間が離れていれば、ほぼ同じ絵のときだけ
        }
    }

    /// 似たものどうしの組。2枚以上のものだけを、撮った順に返す。
    public static func groups(_ items: [MediaItem], _ traits: [UUID: PhotoTraits]) -> [[UUID]] {
        let list = items.filter { $0.kind == .photo && $0.isLoose != true && traits[$0.id] != nil }
            .sorted { ($0.createdAt ?? .distantPast, $0.name) < ($1.createdAt ?? .distantPast, $1.name) }
        var stacks: [[MediaItem]] = []
        for m in list {
            // 少しずつ変わって別の絵までつながらないよう、組の最初の1枚とも比べる
            let t = traits[m.id]!
            var best: (index: Int, distance: Double)?
            for (i, s) in stacks.enumerated() {
                func gap(_ o: MediaItem) -> Double { m.createdAt.flatMap { a in o.createdAt.map { abs(a.timeIntervalSince($0)) } } ?? .infinity }
                let last = s[s.count - 1], near = t.distance(traits[last.id]!), first = t.distance(traits[s[0].id]!)
                guard near < limit(gap: gap(last)), first < max(limit(gap: gap(s[0])), limit(gap: gap(last)) * 1.15) else { continue }
                if best == nil || near < best!.distance { best = (i, near) }
            }
            if let best { stacks[best.index].append(m) } else { stacks.append([m]) }
        }
        return stacks.filter { $0.count > 1 }.map { $0.map(\.id) }
    }

    /// 組の中の順位。先頭がいちばんよい。
    public static func ranked(_ group: [MediaItem], _ traits: [UUID: PhotoTraits]) -> [UUID] {
        let top = max(1e-9, group.compactMap { traits[$0.id]?.sharpness }.max() ?? 1)
        func value(_ m: MediaItem) -> Double {
            let t = traits[m.id]
            return (m.isFavorite ? 10 : 0) - (m.isUtility == true ? 2 : 0) + (m.score ?? 0.5) + 0.8 * (t?.face ?? 0) + 0.5 * min(1, (t?.sharpness ?? 0) / top)
        }
        return group.enumerated().sorted { let a = value($0.element), b = value($1.element); return a == b ? $0.offset < $1.offset : a > b }.map(\.element.id)
    }

    /// 組と代表を書き込む。前に選んであった代表は、同じ組に残っていれば引き継ぐ。
    @discardableResult
    public static func apply(_ items: inout [MediaItem], _ traits: [UUID: PhotoTraits]) -> Int {
        let found = groups(items, traits), index = Dictionary(items.indices.map { (items[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        let old = items
        var taken: Set<UUID> = []
        for i in items.indices { items[i].stackID = nil; items[i].isStackTop = nil }
        for g in found {
            let members = g.compactMap { index[$0].map { old[$0] } }, order = ranked(members, traits)
            let kept = order.first { id in old[index[id]!].isStackTop == true }
            let before = members.first { $0.isStackTop == true }?.stackID
            let id = before.flatMap { taken.insert($0).inserted ? $0 : nil } ?? UUID()
            for m in members { items[index[m.id]!].stackID = id; items[index[m.id]!].isStackTop = m.id == (kept ?? order[0]) }
        }
        return found.count
    }
}

public extension Project {
    var hasStacks: Bool { media.contains { $0.stackID != nil } }
    func stack(_ id: UUID) -> [MediaItem] { media.filter { $0.stackID == id }.sorted { ($0.createdAt ?? .distantPast, $0.name) < ($1.createdAt ?? .distantPast, $1.name) } }

    /// 組の代表を選び直す。前の代表をタイムラインで使っていれば、そこも入れ替える。入れ替えた数を返す。
    @discardableResult
    mutating func setStackTop(_ id: UUID) -> Int {
        guard let new = media(id), let s = new.stackID, let old = media.first(where: { $0.stackID == s && $0.isStackTop == true })?.id, old != id else { return 0 }
        for i in media.indices where media[i].stackID == s { media[i].isStackTop = media[i].id == id }
        var n = 0
        for t in tracks.indices { for c in tracks[t].clips.indices where tracks[t].clips[c].mediaID == old {
            tracks[t].clips[c].content = .media(id); tracks[t].clips[c].name = new.name; tracks[t].clips[c].colorMatch = nil
            tracks[t].clips[c].focusX = new.focusX ?? 0.5; tracks[t].clips[c].focusY = new.focusY ?? 0.5; n += 1
        } }
        // 棚の同じ場所に出し続ける
        if let i = media.firstIndex(where: { $0.id == id }), let j = media.firstIndex(where: { $0.id == old }) { media.swapAt(i, j) }
        return n
    }
    /// 1枚を組から外す。残りが1枚になったら組をやめる。
    mutating func leaveStack(_ id: UUID) {
        guard let i = media.firstIndex(where: { $0.id == id }), let s = media[i].stackID else { return }
        let wasTop = media[i].isStackTop == true
        media[i].stackID = nil; media[i].isStackTop = nil; media[i].isLoose = true
        let rest = media.indices.filter { media[$0].stackID == s }
        if rest.count < 2 { for k in rest { media[k].stackID = nil; media[k].isStackTop = nil } }
        else if wasTop, let k = rest.max(by: { (media[$0].score ?? 0) < (media[$1].score ?? 0) }) { media[k].isStackTop = true }
    }
    mutating func removeStacks() { for i in media.indices { media[i].stackID = nil; media[i].isStackTop = nil; media[i].isLoose = nil } }
}
