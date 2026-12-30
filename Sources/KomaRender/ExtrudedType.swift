import CoreText
import Foundation
import KomaCore

/// Tessellate real glyph outlines, including counters. A sweep between consecutive
/// vertex heights forms trapezoids on the front and rear. Side walls follow every edge.
public enum ExtrudedType {
    private struct Edge {
        let a:CGPoint,b:CGPoint
        func x(_ y:Double) -> Double { a.x+(y-a.y)*(b.x-a.x)/(b.y-a.y) }
        func spans(_ y:Double) -> Bool { min(a.y,b.y) < y && y < max(a.y,b.y) }
    }
    private static func outline(_ path:CGPath) -> [Edge] {
        var edges = [Edge](), start = CGPoint.zero, current = CGPoint.zero
        func line(_ b:CGPoint) {
            if hypot(b.x-current.x,b.y-current.y) > 0.0001 { edges.append(Edge(a:current,b:b)) }
            current = b
        }
        func sample(_ a:CGPoint,_ b:CGPoint,_ t:Double) -> CGPoint { CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t) }
        path.applyWithBlock { raw in
            let element = raw.pointee
            switch element.type {
            case .moveToPoint: start = element.points[0]; current = start
            case .addLineToPoint: line(element.points[0])
            case .addQuadCurveToPoint:
                let a = current,b = element.points[0],c = element.points[1]
                let n = Int(ceil(hypot(2*b.x-a.x-c.x,2*b.y-a.y-c.y).squareRoot())).clamped(to:2...14)
                for i in 1...n {
                    let f = Double(i)/Double(n)
                    line(sample(sample(a,b,f),sample(b,c,f),f))
                }
            case .addCurveToPoint:
                let a = current,b = element.points[0],c = element.points[1],d = element.points[2]
                for i in 1...10 {
                    let f = Double(i)/10.0
                    let x = sample(a,b,f),y = sample(b,c,f),z = sample(c,d,f)
                    line(sample(sample(x,y,f),sample(y,z,f),f))
                }
            case .closeSubpath: line(start)
            @unknown default: break
            }
        }
        return edges
    }
    public static func make(_ text:String, font:String = "HiraginoSans-W7", depth:Double = 0.16) throws -> Model3D {
        let content = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...80).contains(content.count),content.utf16.count <= 320,depth.isFinite else { throw StudioError("立体文字は 1〜80 文字で入力してください。") }
        let face = CTFontCreateWithName(font as CFString,100,nil)
        let attribute = NSAttributedString.Key(kCTFontAttributeName as String)
        let string = NSAttributedString(string:content,attributes:[attribute:face])
        let line = CTLineCreateWithAttributedString(string)
        let width = max(1,CTLineGetTypographicBounds(line,nil,nil,nil))
        let thick = Float(depth.clamped(to:0.01...1)*50)
        var part = MeshBatch.Part(name:content)
        let front = SIMD3<Float>(0,0,1),back = SIMD3<Float>(0,0,-1)
        func point(_ p:CGPoint,_ z:Float,_ n:SIMD3<Float>? = nil) -> ShapeVertex {
            ShapeVertex(SIMD3(Float(p.x),Float(p.y),z),n,SIMD2(Float(p.x/width),Float(0.92-p.y*0.01)))
        }
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { throw StudioError("このフォントで輪郭を読み取れません。") }
        for run in runs {
            let n = CTRunGetGlyphCount(run)
            let attrs = CTRunGetAttributes(run) as NSDictionary
            let actual = attrs[kCTFontAttributeName].map { $0 as! CTFont } ?? face
            var glyphs = [CGGlyph](repeating:0,count:n),positions = [CGPoint](repeating:.zero,count:n)
            CTRunGetGlyphs(run,CFRange(location:0,length:n),&glyphs)
            CTRunGetPositions(run,CFRange(location:0,length:n),&positions)
            for i in 0..<n {
                var m = CGAffineTransform(translationX:positions[i].x,y:positions[i].y)
                guard let path = CTFontCreatePathForGlyph(actual,glyphs[i],&m) else { continue }
                let edges = outline(path)
                guard edges.count <= 6000 else { throw StudioError("輪郭が複雑です。別のフォントを選んでください。") }
                for e in edges {
                    let a = point(e.a,thick),b = point(e.b,thick),c = point(e.b,-thick),d = point(e.a,-thick)
                    try part.face(a,b,c); try part.face(a,c,d)
                }
                let rows = Set(edges.flatMap { [$0.a.y,$0.b.y] }).sorted()
                for (y0,y1) in zip(rows,rows.dropFirst()) where y1-y0 > 0.000001 {
                    let mid = (y0+y1)/2
                    let sides = edges.filter { $0.spans(mid) }.sorted { $0.x(mid) < $1.x(mid) }
                    for j in stride(from:0,to:sides.count-1,by:2) {
                        let l = sides[j],r = sides[j+1]
                        let a = CGPoint(x:l.x(y0),y:y0),b = CGPoint(x:r.x(y0),y:y0)
                        let c = CGPoint(x:r.x(y1),y:y1),d = CGPoint(x:l.x(y1),y:y1)
                        try part.face(point(a,thick,front),point(b,thick,front),point(c,thick,front))
                        try part.face(point(a,thick,front),point(c,thick,front),point(d,thick,front))
                        try part.face(point(c,-thick,back),point(b,-thick,back),point(a,-thick,back))
                        try part.face(point(d,-thick,back),point(c,-thick,back),point(a,-thick,back))
                    }
                }
            }
        }
        var batch = MeshBatch(); try batch.append(part)
        guard var o = try batch.finish().models.first else { throw StudioError("描ける文字がありません。") }
        o.tint = RGBA(hex:"#F9C279"); o.metal = 0.52; o.roughness = 0.25
        return o
    }
}
