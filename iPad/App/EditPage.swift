import SwiftUI

/// 下の段にいつも出ている再生の操作
struct TransportBar: View {
    /// 上の帯に時刻が出ているときは、ここではコマ数を見せる
    var showsCode = true
    @Environment(Link.self) private var link
    var body: some View {
        HStack(spacing: 8) {
            key("prevCut", "前の切れ目")
            RepeatKey(symbol: "chevron.left", name: "1 コマ戻る") { link.jog(-1) }
            key("back", "逆に再生")
            Button { link.run("toggle") } label: { Image(systemName: link.transport.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 24)) }
                .buttonStyle(KeyStyle(isStrong: true)).frame(maxWidth: 170).accessibilityLabel(link.transport.isPlaying ? "停止" : "再生")
            key("forward", "先へ速く再生")
            RepeatKey(symbol: "chevron.right", name: "1 コマ進む") { link.jog(1) }
            key("nextCut", "次の切れ目")
            VStack(spacing: 1) {
                let count = "\(link.transport.frame) / \(link.timeline.duration)", speed = link.transport.shuttle == 0 ? nil : String(format: "%g 倍", link.transport.shuttle)
                Text(showsCode ? link.transport.code : count).font(.system(size: 15, weight: .medium, design: showsCode ? .monospaced : .default).monospacedDigit()).foregroundStyle(Ink.text).lineLimit(1).minimumScaleFactor(0.6)
                Text(speed ?? (showsCode ? count + " コマ" : "コマ")).font(.caption2.monospacedDigit()).foregroundStyle(Ink.dim)
            }.frame(width: 128)
        }
        .padding(.horizontal, 14).padding(.vertical, 9).frame(height: 72).background(Ink.panel)
    }
    private func key(_ id: String, _ name: String) -> some View {
        Button { link.run(id) } label: { Image(systemName: commandSymbol(id)).font(.system(size: 19)) }.buttonStyle(KeyStyle()).accessibilityLabel(name)
    }
}

/// 文字つきのボタン
struct CommandKey: View {
    let id: String
    var label: String?
    @Environment(Link.self) private var link
    private var isOn: Bool { id == "loop" ? link.status.isLooping : id == "snap" ? link.status.isSnapping : false }
    var body: some View {
        Button { link.run(id) } label: {
            VStack(spacing: 5) {
                Image(systemName: commandSymbol(id)).font(.system(size: 19, weight: .medium)).frame(height: 23)
                Text(label ?? link.commands.first { $0.id == id }?.label ?? id).font(.caption.weight(.medium)).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
            }.padding(5)
        }.buttonStyle(KeyStyle(isOn: isOn)).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct Monitor: View {
    @Environment(Link.self) private var link
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.black)
            if let p = link.picture { Image(uiImage: p).resizable().scaledToFit().accessibilityLabel("Mac の再生画面") }
            else if link.isLive { ProgressView() }
        }.clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct EditPage: View {
    @Environment(Link.self) private var link
    private let keys: [(String, String)] = [("in", "イン"), ("out", "アウト"), ("clear", "区間を解除"), ("split", "分割"), ("head", "手前を切る"), ("tail", "後ろを切る"), ("markMain", "カットを選ぶ"), ("rippleDelete", "削除して詰める"), ("marker", "マーカー")]
    var body: some View {
        GeometryReader { g in
            if g.size.width > g.size.height {
                let side = min(360, g.size.width * 0.32)
                HStack(spacing: 14) {
                    VStack(spacing: 12) { Monitor(); Strip().frame(height: min(210, g.size.height * 0.34)) }
                    VStack(spacing: 12) { grid; JogWheel().frame(width: min(side, g.size.height * 0.52), height: min(side, g.size.height * 0.52)) }.frame(width: side)
                }.padding(14)
            } else {
                VStack(spacing: 12) {
                    Monitor().frame(height: g.size.height * 0.34); Strip().frame(height: g.size.height * 0.2)
                    HStack(spacing: 14) { grid; JogWheel().aspectRatio(1, contentMode: .fit).frame(width: g.size.width * 0.46) }
                }.padding(14)
            }
        }
    }
    private var grid: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(0..<3, id: \.self) { r in GridRow { ForEach(0..<3, id: \.self) { c in CommandKey(id: keys[r * 3 + c].0, label: keys[r * 3 + c].1) } } }
        }.frame(maxHeight: 290)
    }
}

/// 回した角度だけコマを送る。ゆっくりなら 1 コマずつ、速く回すと大きく動く。
struct JogWheel: View {
    @Environment(Link.self) private var link
    @State private var angle = 0.0
    @State private var last: (angle: Double, at: Date)?
    @State private var rest = 0.0
    private static let step = 12.0
    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height), mid = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            ZStack {
                Circle().fill(Ink.raised).overlay(Circle().strokeBorder(Ink.line, lineWidth: 1))
                ForEach(0..<30, id: \.self) { i in
                    Capsule().fill(i == 0 ? Ink.mark : Ink.faint.opacity(i % 5 == 0 ? 0.9 : 0.45)).frame(width: i == 0 ? 4 : 2, height: i % 5 == 0 ? d * 0.065 : d * 0.04).offset(y: -d * 0.445).rotationEffect(.degrees(Double(i) * 12 + angle))
                }
                Circle().fill(Ink.canvas).frame(width: d * 0.24, height: d * 0.24).offset(y: -d * 0.24).rotationEffect(.degrees(angle)).opacity(0.75)
                VStack(spacing: 2) { Text("ジョグ").font(.caption.weight(.medium)); Text("回してコマ送り").font(.caption2).foregroundStyle(Ink.faint) }.foregroundStyle(Ink.dim)
            }
            .frame(width: d, height: d).position(mid).contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let x = v.location.x - mid.x, y = v.location.y - mid.y
                // 中心の近くは少し触れただけで角度が大きく変わるので使わない
                guard hypot(x, y) > d * 0.1 else { last = nil; return }
                let now = atan2(y, x) * 180 / .pi
                defer { last = (now, v.time) }
                guard let l = last else { return }
                var move = now - l.angle; if move > 180 { move -= 360 } else if move < -180 { move += 360 }
                angle += move
                let speed = abs(move) / max(0.004, v.time.timeIntervalSince(l.at))
                rest += move / Self.step * (speed < 260 ? 1 : min(12, pow(speed / 260, 1.6)))
                let n = Int(rest.rounded(.towardZero)); if n != 0 { rest -= Double(n); link.jog(n) }
            }.onEnded { _ in last = nil; rest = 0 })
        }
        .accessibilityElement().accessibilityLabel("ジョグ").accessibilityValue(link.transport.code)
        .accessibilityAdjustableAction { link.jog($0 == .increment ? 1 : -1) }
    }
}

/// 作品全体の並び。なぞると再生位置が動き、クリップを軽く押すと選べる。
struct Strip: View {
    @Environment(Link.self) private var link
    @State private var start: Double?
    @State private var zoom = 1.0
    @State private var base = 1.0
    private func color(_ t: RemoteTimeline.Tint) -> Color {
        switch t { case .media: Color(hex: 0x4B78B8); case .title: Color(hex: 0x8A62B5); case .shape: Color(hex: 0x3F9688); case .other: Color(hex: 0x7A6A52); case .sound: Color(hex: 0x4C8F5B) }
    }
    var body: some View {
        GeometryReader { g in
            let t = link.timeline, total = Double(max(1, t.duration)), span = total / zoom
            // 拡大中は再生位置を追いかける
            let from = min(max(0, Double(link.transport.frame) - span / 2), total - span), k = g.size.width / span
            let rows = max(1, t.tracks.count), high = min(38, max(7, (g.size.height - 18) / Double(rows)))
            Canvas { c, size in
                let chosen = Set(link.status.selection)
                if let r = link.status.range { c.fill(Path(CGRect(x: (Double(r.lowerBound) - from) * k, y: 0, width: Double(r.count) * k, height: size.height)), with: .color(Ink.mark.opacity(0.16))) }
                for (i, track) in t.tracks.enumerated() {
                    let y = 16 + Double(i) * high
                    for x in track.clips where Double(x.end) > from && Double(x.start) < from + span {
                        let box = CGRect(x: (Double(x.start) - from) * k, y: y + 1, width: max(1.5, Double(x.count) * k - 1), height: high - 2), shape = Path(roundedRect: box, cornerRadius: min(4, high / 4))
                        c.fill(shape, with: .color(color(x.tint).opacity(track.isLocked ? 0.45 : 1)))
                        if chosen.contains(x.id) { c.stroke(shape, with: .color(Ink.mark), lineWidth: 2.5) }
                        if box.width > 44, high > 17 {
                            var inner = c; inner.clip(to: shape)
                            inner.draw(Text(x.name).font(.system(size: 11)).foregroundStyle(.white), at: CGPoint(x: max(box.minX, 0) + 6, y: box.midY), anchor: .leading)
                        }
                    }
                }
                for m in t.markers where Double(m) >= from && Double(m) <= from + span { c.fill(Path(ellipseIn: CGRect(x: (Double(m) - from) * k - 3, y: 5, width: 6, height: 6)), with: .color(Ink.good)) }
                let p = (Double(link.transport.frame) - from) * k
                c.fill(Path(CGRect(x: p - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
                c.fill(Path(roundedRect: CGRect(x: p - 6, y: 0, width: 12, height: 12), cornerRadius: 3), with: .color(.white))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6).onChanged { v in
                // 拡大中は並びをつかんで動かす。Mac から戻る位置は少し遅れるので、始めた位置から数える。
                let s = start ?? Double(link.transport.frame); start = s
                let f = zoom == 1 ? v.location.x / k : s - v.translation.width / k
                link.seek(Int(min(max(0, f), total - 1)))
            }.onEnded { _ in start = nil })
            .simultaneousGesture(SpatialTapGesture().onEnded { v in
                let f = Int(from + v.location.x / k), i = Int((v.location.y - 16) / high)
                if v.location.y >= 16, t.tracks.indices.contains(i), let c = t.tracks[i].clips.first(where: { $0.start <= f && f < $0.end }) { link.send(.select(c.id, adding: false)) } else { link.seek(min(max(0, f), t.duration - 1)) }
            })
            .simultaneousGesture(MagnifyGesture().onChanged { zoom = min(max(1, base * $0.magnification), max(1, total / Double(t.base * 4))) }.onEnded { _ in base = zoom })
        }
        .padding(8).background(Ink.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .bottomTrailing) { if zoom > 1.01 { Button("全体") { zoom = 1; base = 1 }.font(.caption.weight(.medium)).padding(.horizontal, 12).frame(height: 32).background(Ink.raised, in: Capsule()).padding(10) } }
        .accessibilityElement(children: .contain).accessibilityLabel("タイムライン")
    }
}
