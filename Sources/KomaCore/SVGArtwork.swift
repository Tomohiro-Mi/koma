import Foundation
import CoreGraphics

/// SVG geometry is expanded into ordinary Koma paths. It never executes a
/// script, follows a URL, opens a font or resolves an XML entity.
public enum SVGArtwork {
    public struct Imported:Sendable {
        public let artwork:VectorArtwork
        public let notes:[String]
    }
    public static func read(_ data:Data,canvas:CGSize,fit:Double = 0.85) throws -> Imported {
        guard data.count <= 12*1024*1024,canvas.width > 0,canvas.height > 0,fit > 0,fit <= 1 else { throw SVGNumbers.malformed }
        let root = try EditXML.root(data)
        guard root.localName == "svg" else { throw StudioError("SVG ファイルを選択してください。") }
        let box:[Double]
        if let raw = root.field("viewBox") { box = try SVGNumbers.list(raw) }
        else { box = [0,0,scalar(root.field("width"),0),scalar(root.field("height"),0)] }
        guard box.count == 4,box[2] > 0,box[3] > 0 else { throw StudioError("SVG には viewBox または幅と高さが必要です。") }
        let w = canvas.width,h = canvas.height,unit = min(w,h)
        let scale = fit*min(w/box[2],h/box[3])
        let world = CGAffineTransform(translationX:(w-scale*box[2])/2,y:(h-scale*box[3])/2).scaledBy(x:scale,y:scale)
            .translatedBy(x:-box[0],y:-box[1])
        var art = VectorArtwork(),notes = Set<String>(),ramps = [String:VectorGradient]()
        art.shapes = []
        func gradient(_ node:XMLElement) {
            guard let id = node.field("id") else { return }
            if node.field("gradientUnits") == "userSpaceOnUse" || node.field("gradientTransform") != nil {
                notes.insert("一部のグラデーションを図形の幅・高さに合わせました。")
            }
            var g = VectorGradient()
            g.x1 = scalar(node.field("x1"),0);g.x2 = scalar(node.field("x2"),1)
            g.y1 = scalar(node.field("y1"),0);g.y2 = scalar(node.field("y2"),0)
            if max(abs(g.x1),abs(g.y1),abs(g.x2),abs(g.y2)) > 4 {
                g.x1 = (g.x1-box[0])/box[2];g.x2 = (g.x2-box[0])/box[2]
                g.y1 = (g.y1-box[1])/box[3];g.y2 = (g.y2-box[1])/box[3]
            }
            g.stops = [];g.colors = []
            for stop in node.childrenNamed("stop") {
                let a = style(stop)
                g.stops.append(max(g.stops.last ?? 0,scalar(stop.field("offset"),0).clamped(to:0...1)))
                var v = color(a["stop-color"] ?? "black",notes:&notes)
                v.a *= scalar(a["stop-opacity"],1).clamped(to:0...1)
                g.colors.append(v)
            }
            if g.valid { ramps[id] = g }
        }
        for node in root.nodes {
            if node.localName == "defs" { for child in node.childrenNamed("linearGradient") { gradient(child) } }
            if node.localName == "linearGradient" { gradient(node) }
        }
        var count = 0
        func visit(_ node:XMLElement,_ parent:CGAffineTransform,_ attributes:[String:String],_ alpha:Double,_ depth:Int) throws {
            guard depth < 48 else { throw StudioError("SVG の入れ子が深すぎます。") }
            let name = node.localName ?? ""
            if ["defs","metadata","title","desc","linearGradient","script","namedview"].contains(name) { return }
            let local = style(node)
            let opacity = alpha*scalar(local["opacity"],1).clamped(to:0...1)
            let a = attributes.merging(local) { _,v in v }
            if a["display"] == "none" || a["visibility"] == "hidden" || opacity == 0 { return }
            if a["class"] != nil || a["clip-path"] != nil || a["filter"] != nil || a["mask"] != nil { notes.insert("CSS クラス、切り抜き、フィルタは省きました。") }
            let m = try transform(node.field("transform") ?? "").concatenating(parent)
            guard [m.a,m.b,m.c,m.d,m.tx,m.ty].allSatisfy({ abs($0) < 1e12 }) else { throw SVGNumbers.malformed }
            if name == "g" || name == "svg" || name == "a" {
                for child in node.nodes { try visit(child,m,a,opacity,depth+1) }
                return
            }
            guard let paths = try geometry(node,name) else {
                notes.insert("「\(String(name.prefix(36)))」は対象外です。必要に応じて輪郭に変換してください。");return
            }
            guard !paths.isEmpty else { return }
            var mapped = [VectorSubpath]()
            for p in paths {
                let knots = p.contour.points.map { v -> CurveKnot in
                    let point = CGPoint(x:v.x,y:v.y).applying(m)
                    var k = CurveKnot(point.x/w,point.y/h)
                    k.inX = (v.inX*m.a+v.inY*m.c)/w;k.inY = (v.inX*m.b+v.inY*m.d)/h
                    k.outX = (v.outX*m.a+v.outY*m.c)/w;k.outY = (v.outX*m.b+v.outY*m.d)/h
                    return k
                }
                count += knots.count
                guard count <= 32768 else { throw StudioError("SVG が複雑すぎます。頂点数を 32,768 点までに減らしてください。") }
                mapped.append(VectorSubpath(knots,closed:p.closed))
            }
            var shape = VectorShape(mapped)
            shape.label = String((node.field("aria-label") ?? node.field("id") ?? "\(name) \(art.shapes.count+1)").prefix(256))
            shape.opacity = opacity;shape.evenOdd = a["fill-rule"] == "evenodd"
            shape.round = a["stroke-linecap"] == "round" || a["stroke-linejoin"] == "round"
            let fill = a["fill"] ?? "black", stroke = a["stroke"] ?? "none", current = a["color"] ?? "black"
            let fillOpacity = scalar(a["fill-opacity"],1).clamped(to:0...1)
            if fill.hasPrefix("url(#"),fill.hasSuffix(")"),var ramp = ramps[String(fill.dropFirst(5).dropLast())] {
                for i in ramp.colors.indices { ramp.colors[i].a *= fillOpacity }
                shape.gradient = ramp;shape.fill = ramp.colors[0]
            } else {
                shape.fill = color(fill == "currentColor" ? current : fill,notes:&notes)
                shape.fill.a *= fillOpacity
            }
            shape.stroke = color(stroke == "currentColor" ? current : stroke,notes:&notes)
            shape.stroke.a *= scalar(a["stroke-opacity"],1).clamped(to:0...1)
            let pixel = sqrt(abs(m.a*m.d-m.b*m.c))/unit
            shape.width = max(0,scalar(a["stroke-width"],1)*pixel)
            if let dash = a["stroke-dasharray"],dash != "none" {
                let d = try SVGNumbers.list(dash)
                if let first = d.first {
                    shape.dash = max(0,first*pixel)
                    if d.contains(where:{ $0 != first }) { notes.insert("破線の間隔を均等にしました。") }
                }
            }
            art.shapes.append(shape)
            guard art.shapes.count <= 1024 else { throw StudioError("SVG の図形数は 1,024 までです。") }
        }
        try visit(root,world,[:],1,0)
        guard !art.shapes.isEmpty else { throw StudioError("編集できるパスがありません。画像や文字は輪郭に変換してください。") }
        try art.validate();return Imported(artwork:art,notes:notes.sorted())
    }

    private static func style(_ e:XMLElement) -> [String:String] {
        var result = [String:String]()
        for n in e.attributes ?? [] {
            if let name = n.name,let value = n.stringValue, !["d","id","points","transform","style"].contains(name) { result[name] = value }
        }
        for field in (e.field("style") ?? "").split(separator:";") {
            let pair = field.split(separator:":",maxSplits:1)
            if pair.count == 2 {
                result[pair[0].trimmingCharacters(in:.whitespacesAndNewlines)] = pair[1].trimmingCharacters(in:.whitespacesAndNewlines)
            }
        }
        return result
    }
    private static func scalar(_ raw:String?,_ fallback:Double) -> Double {
        guard var value = raw?.trimmingCharacters(in:.whitespacesAndNewlines) else { return fallback }
        let percent = value.hasSuffix("%")
        if value.hasSuffix("px") { value.removeLast(2) }
        if percent { value.removeLast() }
        guard let number = Double(value), abs(number) <= 1e9 else { return fallback }
        return percent ? number/100 : number
    }
    private static func color(_ raw:String,notes:inout Set<String>) -> RGBA {
        let s = raw.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        if s == "none" || s == "transparent" { return .clear }
        if s.hasPrefix("#") && s.dropFirst().allSatisfy(\.isHexDigit) {
            if [4,5].contains(s.count) { return RGBA(hex:s.dropFirst().map { "\($0)\($0)" }.joined()) }
            if [7,9].contains(s.count) { return RGBA(hex:s) }
        }
        if s.hasPrefix("rgb"),let l = s.firstIndex(of:"("),s.last == ")" {
            let t = s[s.index(after:l)...].dropLast().split { $0 == "," || $0 == "/" || $0.isWhitespace }
            if t.count == 3 || t.count == 4 {
                let v = t.enumerated().map { i,a in (scalar(String(a),0)/(a.last == "%" || i == 3 ? 1 : 255)).clamped(to:0...1) }
                return RGBA(v[0],v[1],v[2],v.count == 4 ? v[3] : 1)
            }
        }
        let named = ["black":"000000","white":"ffffff","red":"ff0000","green":"008000","blue":"0000ff","yellow":"ffff00",
                     "cyan":"00ffff","magenta":"ff00ff","orange":"ffa500","pink":"ffc0cb","purple":"800080","gray":"808080",
                     "grey":"808080","teal":"008080","lime":"00ff00","navy":"000080","gold":"ffd700","silver":"c0c0c0","aqua":"00ffff"]
        if let hex = named[s] { return RGBA(hex:hex) }
        notes.insert("未対応の色指定を黒で置き換えました。");return .black
    }


    private static func geometry(_ e:XMLElement,_ name:String) throws -> [VectorSubpath]? {
        func v(_ key:String) -> Double { scalar(e.field(key),0) }
        var d = ""
        switch name {
        case "path": d = e.field("d") ?? ""
        case "line":return [VectorSubpath([CurveKnot(v("x1"),v("y1")),CurveKnot(v("x2"),v("y2"))])]
        case "polygon","polyline":d = "M "+(e.field("points") ?? "")+(name == "polygon" ? " Z" : "")
        case "circle","ellipse":
            let x = v("cx"),y = v("cy"),a = name == "circle" ? v("r") : v("rx"),b = name == "circle" ? a : v("ry")
            guard a > 0,b > 0 else { return [] }
            d = "M\(x-a) \(y) A\(a) \(b) 0 0 1 \(x+a) \(y) A\(a) \(b) 0 0 1 \(x-a) \(y)Z"
        case "rect":
            let x = v("x"), y = v("y"),w = v("width"),h = v("height")
            guard w > 0,h > 0 else { return [] }
            let a = min(w/2,scalar(e.field("rx"),v("ry"))), b = min(h/2,scalar(e.field("ry"),v("rx")))
            if a > 0 && b > 0 {
                let arc = " A \(a) \(b) 0 0 1 "
                d = "M\(x+a) \(y) H\(x+w-a)\(arc)\(x+w) \(y+b) V\(y+h-b)\(arc)\(x+w-a) \(y+h) H\(x+a)\(arc)\(x) \(y+h-b) V\(y+b)\(arc)\(x+a) \(y) Z"
            } else { d = "M\(x) \(y) h\(w) v\(h) h\(-w) Z" }
        default:return nil
        }
        var scanner = SVGNumbers(d)
        return try scanner.paths()
    }
    private static func transform(_ text:String) throws -> CGAffineTransform {
        var m = CGAffineTransform.identity
        if text.isEmpty { return m }
        let pieces = text.split(separator:")")
        guard pieces.count <= 64 else { throw SVGNumbers.malformed }
        for step in pieces {
            let part = step.split(separator:"(",maxSplits:1)
            if part.count == 1,part[0].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { continue }
            guard part.count == 2 else { throw SVGNumbers.malformed }
            let key = part[0].trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:",")))
            let v = try SVGNumbers.list(String(part[1]))
            switch (key,v.count) {
            case ("translate",1...2):m = m.translatedBy(x:v[0],y:v.count == 1 ? 0 : v[1])
            case ("scale",1...2):m = m.scaledBy(x:v[0],y:v.count == 1 ? v[0] : v[1])
            case ("rotate",1):m = m.rotated(by:v[0] * .pi/180)
            case ("rotate",3):m = m.translatedBy(x:v[1],y:v[2]).rotated(by:v[0] * .pi/180).translatedBy(x:-v[1],y:-v[2])
            case ("matrix",6):m = CGAffineTransform(a:v[0],b:v[1],c:v[2],d:v[3],tx:v[4],ty:v[5]).concatenating(m)
            case ("skewX",1):m = CGAffineTransform(a:1,b:0,c:tan(v[0] * .pi/180),d:1,tx:0,ty:0).concatenating(m)
            case ("skewY",1):m = CGAffineTransform(a:1,b:tan(v[0] * .pi/180),c:0,d:1,tx:0,ty:0).concatenating(m)
            default:throw SVGNumbers.malformed
            }
        }
        return m
    }
    /// Static, editable artwork in canvas coordinates. Timing and effect stacks
    /// are deliberately not baked into the SVG.
    public static func write(_ art:VectorArtwork,canvas:CGSize) throws -> Data {
        try art.validate()
        let w = canvas.width,h = canvas.height,u = min(w,h)
        guard w > 0,h > 0 else { throw SVGNumbers.malformed }
        var lines = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
                     "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(w) \(h)\" width=\"\(w)\" height=\"\(h)\">","<defs>"]
        for (i,s) in art.shapes.enumerated() {
            guard let g = s.gradient else { continue }
            lines.append("<linearGradient id=\"r\(i)\" x1=\"\(g.x1)\" y1=\"\(g.y1)\" x2=\"\(g.x2)\" y2=\"\(g.y2)\">")
            for (t,c) in zip(g.stops,g.colors) { lines.append("<stop offset=\"\(t)\" stop-color=\"\(c.hex)\" stop-opacity=\"\(c.a)\"/>") }
            lines.append("</linearGradient>")
        }
        lines.append("</defs>")
        for (i,s) in art.shapes.enumerated() {
            var parts = [String]()
            for p in s.paths {
                let a = p.contour.points
                guard let first = a.first else { continue }
                parts.append("M\(first.x*w) \(first.y*h)")
                for j in 0..<(p.closed ? a.count : a.count-1) {
                    let l = a[j],r = a[(j+1)%a.count]
                    parts.append("C\((l.x+l.outX)*w) \((l.y+l.outY)*h) \((r.x+r.inX)*w) \((r.y+r.inY)*h) \(r.x*w) \(r.y*h)")
                }
                if p.closed { parts.append("Z") }
            }
            let fill = s.gradient == nil ? s.fill.hex : "url(#r\(i))"
            let dash = s.dash > 0 ? " stroke-dasharray=\"\(s.dash*u) \(s.dash*u)\"" : ""
            let style = "fill=\"\(fill)\" fill-opacity=\"\(s.gradient == nil ? s.fill.a : 1)\" fill-rule=\"\(s.evenOdd ? "evenodd" : "nonzero")\""
            let stroke = "stroke=\"\(s.stroke.hex)\" stroke-opacity=\"\(s.stroke.a)\" stroke-width=\"\(s.width*u)\" stroke-linecap=\"\(s.round ? "round" : "butt")\" stroke-linejoin=\"\(s.round ? "round" : "miter")\""
            lines.append("<path id=\"shape\(i)\" aria-label=\"\(EditXML.escape(s.label))\" opacity=\"\(s.opacity)\" \(style) \(stroke)\(dash) d=\"\(parts.joined(separator:" "))\"/>")
        }
        lines.append("</svg>");return Data(lines.joined(separator:"\n").utf8)
    }
}

