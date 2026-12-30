import Foundation

public struct CompositeGraph:Codable,Hashable,Sendable {
    public typealias Node = CompositeNode
    public enum Example:String,CaseIterable,Sendable {
        case simple = "基本の合成",ink = "インクと紙",glow = "ネオン",double = "色ずれ",portal = "円形ワイプ"
        case water = "水面",ripple = "揺らぎ",pop = "縁と影",chroma = "透過と光",sky = "空の差し替え"
    }
    public var nodes:[Node] = []
    public var enabled = true
    public var output:UUID?
    public init() {}
    public var links:[UUID] { nodes.compactMap(\.layer) }
    public var concealed:[UUID] {
        guard enabled else { return [] }
        return (try? order())?.compactMap { i in
            let n = nodes[i]
            return n.enabled && n.hideLayer ? n.layer:nil
        } ?? []
    }
    public func index(_ id:UUID?) -> Int? { id.flatMap { key in nodes.firstIndex { $0.id == key } } }
    public func label(_ id:UUID?) -> String {
        guard let i = index(id) else { return id == nil ? "元画像":"参照切れ" }
        return "\(i+1)  "+nodes[i].label
    }
    /// Walk the reachable part exactly once. A disabled node is an A bypass.
    /// Validation checks inactive connections too, so re-enabling is always safe.
    public func order(all:Bool = false) throws -> [Int] {
        guard nodes.count <= 96 else { throw StudioError("1 つの合成には 96 ノードまで使用できます。") }
        let ix = Dictionary(nodes.indices.map { (nodes[$0].id,$0) },uniquingKeysWith:{ a,_ in a })
        guard ix.count == nodes.count else { throw StudioError("同じ合成ノードが重複しています。") }
        var result = [Int](),done = Set<Int>(),stack = Set<Int>()
        func visit(_ id:UUID) throws {
            guard let i = ix[id] else { throw StudioError("接続先の合成ノードがありません。") }
            if done.contains(i) { return }
            guard stack.insert(i).inserted else { throw StudioError("配線が循環します。「\(nodes[i].label)」への接続を確認してください。") }
            if all || nodes[i].enabled {
                for p in nodes[i].ports { if let other = nodes[i][p] { try visit(other) } }
            } else if let a = nodes[i].a { try visit(a) }
            result.append(i);stack.remove(i);done.insert(i)
        }
        if let output { try visit(output) }
        if all { for n in nodes { try visit(n.id) } }
        return result
    }
    public func validate() throws {
        _ = try order(all:true)
        let w = (nodes.map(\.left).max() ?? 0)+170,h = (nodes.map(\.top).max() ?? 0)+100
        guard w*h < 24_000_000 else { throw StudioError("ノードの間隔を狭めるか、整列してください。") }
        var count = 0
        for n in nodes {
            try n.validate()
            count += n.curves.values.reduce(0) { $0+$1.keys.count }
            guard count <= 300000 else { throw StudioError("合成のキーフレーム数が上限を超えています。") }
        }
    }
    public mutating func remap(_ map:(UUID)->UUID) {
        for i in nodes.indices { if let id = nodes[i].layer { nodes[i].layer = map(id) } }
    }
    public mutating func connect(_ source:UUID?,to id:UUID,port:Node.Port) throws {
        guard let i = index(id),nodes[i].ports.contains(port) else { throw StudioError("この端子は使用できません。") }
        var copy = self
        copy.nodes[i][port] = source;_ = try copy.order(all:true)
        self = copy
    }
    @discardableResult
    public mutating func append(_ kind:Node.Kind,after target:UUID? = nil,other:UUID? = nil,branch:Bool = false) -> UUID {
        let anchor = target ?? output
        var item = Node(kind,a:kind.usesA ? anchor:nil,b:kind.usesB ? other:nil)
        if let i = index(anchor) {
            item.left = nodes[i].left+(kind.usesA ? 146:0)
            item.top = nodes[i].top+(kind.usesA && !branch ? 0:78)
        }
        while nodes.contains(where:{ abs($0.left-item.left) < 124 && abs($0.top-item.top) < 66 }) { item.top += 78 }
        let id = item.id;nodes.append(item)
        if !branch || output == nil { output = id }
        return id
    }
    public mutating func remove(_ id:UUID) {
        guard let i = index(id) else { return }
        let fallback = nodes[i].a
        if output == id { output = fallback }
        nodes.remove(at:i)
        for k in nodes.indices {
            for port in Node.Port.allCases where nodes[k][port] == id { nodes[k][port] = fallback }
        }
    }
    public mutating func layout() {
        guard let list = try? order(all:true) else { return }
        var cols = [UUID:Int](),rows = [Int:Int]()
        for i in list {
            let n = nodes[i]
            let col = (n.ports.compactMap { port in n[port].flatMap { cols[$0] } }.max() ?? -1)+1
            let row = rows[col,default:0]
            nodes[i].left = Double(col)*149;nodes[i].top = Double(row)*78
            cols[n.id] = col;rows[col] = row+1
        }
    }
    public mutating func discardDisconnected() throws {
        let order = try order()
        // Keep the full upstream branches of bypassed operations too.
        var retain = Set(order.map { nodes[$0].id })
        let all = try self.order(all:true)
        for i in all.reversed() where retain.contains(nodes[i].id) {
            for port in nodes[i].ports { if let id = nodes[i][port] { retain.insert(id) } }
        }
        nodes.removeAll { !retain.contains($0.id) }
    }
    public func archive() throws -> Data {
        var copy = self
        for i in copy.nodes.indices { copy.nodes[i].layer = nil }
        try copy.validate()
        let e = JSONEncoder();e.outputFormatting = [.sortedKeys]
        return try e.encode(copy)
    }
    public static func read(_ data:Data) throws -> Self {
        guard data.count < 32*1024*1024 else { throw StudioError("合成ファイルが大きすぎます。") }
        var graph = try JSONDecoder().decode(Self.self,from:data)
        for i in graph.nodes.indices { graph.nodes[i].layer = nil }
        try graph.validate();return graph
    }
    public static func example(_ preset:Example,duration:Double = 3,layer:UUID? = nil) -> Self {
        var q = Self()
        func node(_ kind:Node.Kind,_ a:UUID? = nil,_ b:UUID? = nil,_ tune:(inout Node)->Void = { _ in }) -> UUID {
            var n = Node(kind,a:a,b:b);tune(&n)
            q.nodes.append(n);q.output = n.id
            return n.id
        }
        let main = node(.input)
        let end = max(0.001,duration)
        switch preset {
        case .simple:
            let top = node(.layer) { $0.layer = layer }
            _ = node(.merge,main,top)
        case .ink:
            let edge = node(.edge,main) { $0.set(.strength,2.4) }
            let page = node(.invert,edge)
            let ink = node(.tint,page)
            let paper = node(.noise) { n in
                n.primary = RGBA(0.82,0.77,0.65);n.secondary = .white;n.set(.size,5);n.set(.speed,0)
            }
            _ = node(.merge,ink,paper) { $0.mode = .multiply }
        case .glow:
            let edge = node(.edge,main)
            let colors = node(.tint,edge) { $0.primary = .black;$0.secondary = RGBA(0.2,0.83,1) }
            let neon = node(.light,colors) { $0.set(.size,34);$0.set(.level,0.24);$0.set(.strength,2.4) }
            _ = node(.merge,main,neon) { $0.mode = .screen;$0.set(.mix,0.82) }
        case .double:
            let moved = node(.transform,main) { n in
                n.animate(.x,0,0.01);n.animate(.x,end*0.6,-0.02,ease:.easeInOut);n.animate(.x,end,0.01,ease:.easeInOut)
            }
            _ = node(.channels,main,moved) { $0.mapping = [.br,.ag,.ab,.aa] }
        case .portal:
            let m = node(.mask) { n in
                var c = AnimatedContour(Contour(.ellipse,rect:.init(0.49,0.49,0.02,0.02)))
                c.record(c.base,at:0)
                c.record(Contour(.ellipse,rect:.init(-0.3,-0.3,1.6,1.6)),at:end*0.85)
                n.contour = c;n.set(.feather,12)
            }
            _ = node(.matte,main,m)
        case .water:
            let reflection = node(.mirror,main) { $0.set(.angle,0);$0.set(.cy,0.55) }
            let wave = node(.wave,reflection) { $0.set(.cy,0.44);$0.set(.size,75);$0.set(.strength,1.7) }
            let mask = node(.mask) { n in
                n.contour = AnimatedContour(Contour(.box,rect:.init(-0.05,0.55,1.1,0.5)));n.set(.feather,14)
            }
            _ = node(.grade,wave) { $0.mask = mask;$0.set(.exposure,-0.6);$0.set(.saturation,-0.5) }
        case .ripple:
            let cloud = node(.noise) { n in n.primary = .black;n.secondary = .white;n.set(.speed,0.12) }
            _ = node(.warp,main,cloud)
        case .pop:
            let edge = node(.outline,main) { $0.primary = .white;$0.set(.expand,13) }
            _ = node(.shadow,edge)
        case .chroma:
            let background = node(.layer) { $0.layer = layer }
            let subject = node(.chroma,main)
            let wrap = node(.wrap,subject,background) { $0.set(.size,42) }
            _ = node(.merge,background,wrap)
        case .sky:
            let sky = node(.layer) { $0.layer = layer }
            let matte = node(.chroma,main) { $0.key = ScreenKeyer(.white) }
            let foreground = node(.wrap,matte,sky) { $0.set(.size,16) }
            _ = node(.merge,sky,foreground)
        }
        q.layout();return q
    }
}
