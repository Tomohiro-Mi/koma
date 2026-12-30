import Foundation

public enum ClipAttribute:String,CaseIterable,Codable,Sendable {
    case placement = "位置・回転・拡大",crop = "切り抜き・反転",opacity = "不透明度・合成",border = "枠・影"
    case grade = "基本色補正",look = "フィルター・LUT",nodes = "カラーノード",effects = "エフェクト"
    case lens = "レンズ補正",paint = "ペイント",pins = "メッシュ変形",graph = "合成ノード",controls = "スライダー・リンク"
    case mask = "マスク・キー",contour = "範囲・補修",warp = "四隅・経路",motion = "動き・登場",expression = "式・反復"
    case type = "書体・文字色",letters = "文字の動き",transition = "切り替え"
    case gain = "音量・フェード",voice = "声の補正",role = "音の役割",route = "左右配線・極性"
    public var audio:Bool { [.gain,.voice,.role,.route].contains(self) }
    public static let appearance:Set<ClipAttribute> = [.grade,.look,.nodes,.border,.opacity,.motion,.type,.effects]
    public static let motionSet:Set<ClipAttribute> = [.placement,.opacity,.motion,.letters,.warp,.expression]
}

public struct AttributeTransfer:Codable,Sendable,Equatable {
    public enum Timing:String,CaseIterable,Codable,Sendable {
        case fit = "長さに合わせる",start = "先頭をそろえる",end = "末尾をそろえる",keep = "本体のキーを保持"
    }
    public var attributes:Set<ClipAttribute>
    public var timing:Timing
    public var appendEffects:Bool
    public var effects:Set<UUID>?
    public init(_ attributes:Set<ClipAttribute> = ClipAttribute.appearance,timing:Timing = .fit,
                appendEffects:Bool = false,effects:Set<UUID>? = nil) {
        self.attributes = attributes;self.timing = timing;self.appendEffects = appendEffects;self.effects = effects
    }
    /// Does not copy media identity, clip text, tracking links, source timing,
    /// sync offsets, mic stream or source-dependent automatic gain.
    public func copy(from s:Clip,to target:Clip,fps:FrameRate,sourceFPS:FrameRate? = nil,video:Bool = true,audio:Bool = true) throws -> Clip {
        var c = target
        let rate = Double(max(1,fps)),original = Double(max(1,sourceFPS ?? fps))
        let new = Double(c.duration)/rate,old = Double(s.duration)/original
        guard new > 0,old > 0 else { throw StudioError("長さのないクリップは設定の転送対象外です。") }
        let span = timing == .fit ? new/old:1
        func length(_ frames:Int) -> Int { Int((Double(frames)*span*rate/original).rounded().clamped(to:0...Double(Int32.max))) }
        let shift = timing == .end ? new-old:0
        func seconds(_ t:Double) -> Double { (t-(s.designOffset ?? 0))*span+shift+(target.designOffset ?? 0) }
        func frames(_ t:Int) -> Int {
            let count = (Double(t)/original*span+shift)*rate
            if timing == .fit && t == s.duration-1 && s.duration > 1 { return c.duration-1 }
            return Int(count.rounded().clamped(to:-Double(Int32.max)...Double(Int32.max)))
        }
        func remap(_ list:[Keyframe]) -> [Keyframe] {
            var mapped = [Int:Keyframe]()
            for var k in list { k.time = frames(k.time);mapped[k.time] = k }
            return mapped.values.sorted { $0.time < $1.time }
        }
        func timed(_ path:AnimatedContour) -> AnimatedContour {
            var n = path
            n.keys = path.keys.map { k in var v = k;v.seconds = seconds(k.seconds);return v }
            n.track?.points = (path.track?.points ?? []).map { k in var v = k;v.seconds = seconds(k.seconds);return v }
            return n
        }
        func anim(_ item:LayerAnimation?) -> LayerAnimation? {
            guard var item else { return nil }
            item.duration *= span
            return item
        }
        var keys = Set<AnimProperty>()
        var effectIDs = [UUID:UUID]()
        for property in attributes where property.audio ? audio:video {
            switch property {
            case .lens:c.rig.lens = s.composite?.lens?.timed(seconds)
            case .paint:
                var ink = s.composite?.paint?.timed(seconds)
                if let frozen = ink {
                    for i in frozen.strokes.indices {
                        ink?.strokes[i].layer = nil;ink?.strokes[i].follow = nil
                    }
                }
                c.rig.paint = ink
            case .pins:c.rig.pins = s.composite?.pins?.timed(seconds)
            case .controls:break // Map ports only after effects and title elements are in their final order.
            case .placement:
                c.cell = s.cell;c.transform = s.transform;keys.formUnion([.x,.y,.rotation,.scale])
            case .crop:
                c.crop = s.crop;c.fit = s.fit;c.focusX = s.focusX;c.focusY = s.focusY;c.flipH = s.flipH;c.flipV = s.flipV
            case .opacity:c.opacity = s.opacity;c.blend = s.blend;keys.insert(.opacity)
            case .border:c.borderColor = s.borderColor;c.borderWidth = s.borderWidth;c.cornerRadius = s.cornerRadius;c.shadow = s.shadow
            case .grade:c.color = s.color;c.colorMatch = s.colorMatch
            case .look:
                c.filterID = s.filterID;c.filterAmount = s.filterAmount;c.lutPath = s.lutPath;c.lutAmount = s.lutAmount;c.film = s.film
            case .nodes:
                var graph = s.gradeGraph
                graph?.nodes = (s.gradeGraph?.nodes ?? []).map { node in
                    var n = node
                    n.keys = n.keys.map { k in var v = k;v.seconds = seconds(k.seconds);return v }
                    if let path = node.window?.path { n.window?.path = timed(path) }
                    return n
                }
                try graph?.validate();c.gradeGraph = graph
            case .effects:
                let copied = s.effects.filter { effects?.contains($0.id) ?? true }.map { e in
                    let old = e.id
                    var e = e;e.id = UUID();effectIDs[old] = e.id;e.keyframes = e.keyframes.map(remap);return e
                }
                c.effects = (appendEffects ? c.effects:[])+copied
                if !appendEffects { c.blurAmount = s.blurAmount;keys.insert(.blur) }
            case .mask:
                c.mask = s.mask;c.chromaKey = s.chromaKey;c.removesBackground = s.removesBackground
                var key = s.composite?.keyer
                key?.keys = (s.composite?.keyer?.keys ?? []).map { .init(seconds($0.seconds),$0.pull) }
                // Keep the destination's layer references, never copy foreign IDs.
                key?.still = c.composite?.keyer?.still
                key?.plate = c.composite?.keyer?.plate
                key?.keep = c.composite?.keyer?.keep
                key?.remove = c.composite?.keyer?.remove
                c.rig.keyer = key
            case .contour:
                c.rig.regions = s.rig.regions.map { r in
                    var item = r;item.path = timed(r.path)
                    item.strokes = r.strokes?.map { k in var v = k;v.from = k.from.map(seconds);v.until = k.until.map(seconds);return v }
                    return item
                }
            case .graph:
                var flow = s.composite?.graph
                flow?.nodes = (s.composite?.graph?.nodes ?? []).map { n in
                    var node = n
                    node.curves = n.curves.mapValues { $0.timed(seconds) }
                    if let outline = n.contour { node.contour = timed(outline) }
                    if n.kind == .layer {
                        node.layer = target.composite?.graph?.nodes.first { $0.id == n.id }?.layer
                    }
                    return node
                }
                c.rig.graph = flow
            case .warp:c.rig.warp = s.rig.warp.map(timed);c.rig.route = s.rig.route
            case .motion:
                c.motion = s.motion;c.motionAmount = s.motionAmount;c.animIn = anim(s.animIn);c.animOut = anim(s.animOut);c.animLoop = anim(s.animLoop)
                c.rig.shutter = s.rig.shutter;keys.insert(.draw)
            case .expression:c.rig.formulas = s.rig.formulas;c.rig.repeatLayer = s.rig.repeatLayer
            case .type,.letters:
                guard let from = s.title,var to = c.title else { continue }
                let source = from.elements.filter { $0.kind == .text }
                guard !source.isEmpty else { continue }
                var j = 0
                for i in to.elements.indices where to.elements[i].kind == .text {
                    let a = source[min(j,source.count-1)]
                    var b = to.elements[i];j += 1
                    if property == .type {
                        b.font = a.font;b.size = a.size;b.tracking = a.tracking;b.lineSpacing = a.lineSpacing;b.isVertical = a.isVertical
                        b.align = a.align;b.color = a.color;b.color2 = a.color2;b.strokes = a.strokes;b.shadowColor = a.shadowColor
                        b.shadowX = a.shadowX;b.shadowY = a.shadowY;b.shadowBlur = a.shadowBlur
                        b.plate = a.plate;b.platePadX = a.platePadX;b.platePadY = a.platePadY;b.plateRadius = a.plateRadius
                    } else {
                        b.animIn = anim(a.animIn);b.animOut = anim(a.animOut);b.animLoop = anim(a.animLoop);b.delay = a.delay*span
                        b.letterEffects = a.letterEffects?.map { effect in
                            var e = effect;e.start = seconds(effect.start);e.duration *= span;e.stagger *= span
                            e.keys = effect.keys.map { k in var v = k;v.seconds = seconds(k.seconds);return v }
                            return e
                        }
                    }
                    try b.validateTypography()
                    to.elements[i] = b
                }
                c.title = to
            case .transition:
                c.transition = s.transition
                if let n = s.transition { c.transition?.duration = max(1,min(c.duration,length(n.duration))) }
            case .gain:
                c.audio.volume = s.audio.volume;c.audio.isMuted = s.audio.isMuted
                c.audio.fadeIn = min(c.duration,length(s.audio.fadeIn))
                c.audio.fadeOut = min(c.duration-c.audio.fadeIn,length(s.audio.fadeOut))
                keys.insert(.volume)
            case .voice:c.audio.voice = s.audio.voice
            case .role:c.audio.role = s.audio.role
            case .route:
                c.audio.patch.routing = s.audio.patch.routing;c.audio.patch.inverted = s.audio.patch.inverted
                c.audio.patch.varispeed = s.audio.patch.varispeed
            }
        }
        if timing != .keep {
            for key in keys { c.keyframes[key.rawValue] = s.keyframes[key.rawValue].map(remap) }
        }
        if video,attributes.contains(.controls) {
            var next = s.controls
            for i in next.dials.indices { next.dials[i].curve = next.dials[i].curve.timed(seconds) }
            func remap(_ port:RigParameter) -> RigParameter? {
                switch port {
                case .effect(let id):
                    if let mapped = effectIDs[id] { return .effect(mapped) }
                    guard let i = s.effects.firstIndex(where:{ $0.id == id }),!attributes.contains(.effects),
                          c.effects.indices.contains(i),s.effects[i].type == c.effects[i].type else { return nil }
                    return .effect(c.effects[i].id)
                case .letter(let id,let parameter):
                    guard let original = s.title?.elements,let elements = c.title?.elements,
                          let i = original.firstIndex(where:{ $0.id == id }),elements.indices.contains(i),
                          elements[i].kind == original[i].kind else { return nil }
                    return .letter(elements[i].id,parameter)
                case .node(let id,let key):
                    guard let graph = c.composite?.graph else { return nil }
                    if graph.index(id) != nil { return port }
                    guard let source = s.composite?.graph,let i = source.index(id),graph.nodes.indices.contains(i),
                          graph.nodes[i].kind == source.nodes[i].kind else { return nil }
                    return .node(graph.nodes[i].id,key)
                default:return port
                }
            }
            var probe = c;probe.controls = next
            let all = Set(RigParameter.available(probe,inputs:true))
            var retained = target.controls.bindings.filter { $0.source != nil }
            let reserved = Set(retained.map(\.target))
            for var item in next.bindings where item.source == nil {
                guard let a = remap(item.target),let b = remap(item.input),!reserved.contains(a),
                      all.contains(a),all.contains(b) else { continue }
                item.target = a;item.input = b;item.delay *= span;retained.append(item)
            }
            next.bindings = retained;c.controls = next
        }
        try c.composite?.validate()
        return c
    }
}

public extension Project {
    @discardableResult mutating func pasteAttributes(_ style:AttributeTransfer,from source:Clip,sourceFPS:FrameRate? = nil,onto ids:Set<UUID>) throws -> Int {
        guard !style.attributes.isEmpty else { throw StudioError("移したい設定を選んでください。") }
        var rows = tracks,count = 0
        let media = Dictionary(media.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        for t in rows.indices where !rows[t].isLocked {
            for i in rows[t].clips.indices where ids.contains(rows[t].clips[i].id) {
                let original = rows[t].clips[i]
                guard original.id != source.id else { continue }
                let sound = original.mediaID.flatMap { media[$0] }?.hasAudio == true || original.sequenceID != nil
                let next = try style.copy(from:source,to:original,fps:fps,sourceFPS:sourceFPS,video:rows[t].kind == .video,audio:sound)
                if next != original { rows[t].clips[i] = next;count += 1 }
            }
        }
        var copy = self;copy.tracks = rows
        try copy.validateLayers()
        tracks = rows
        return count
    }
}
