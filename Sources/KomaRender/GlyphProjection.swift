import CoreGraphics
import CoreText
import Foundation
import KomaCore
import simd

struct LetterClock {
    var time:Double
    var duration:Double
    var fps: FrameRate = 30
    var beat = 0.0
    var phase = 0.0
}

extension TitleRenderer {
    struct LetterMove {
        let index:Int
        let center:CGPoint
        let lens:Double
        var matrix = matrix_identity_double4x4
        var opacity = 1.0
        var color:RGBA?
        var stroke:TextStroke?
        var axes:[UInt32:Double] = [:]
        var adjustAdvance = false
        var variation:CTFont?
        var depth:Double {
            let p = matrix*SIMD4(center.x,center.y,0,1)
            return p.z
        }
        var perspective:Bool { abs(matrix.columns.0.z)+abs(matrix.columns.1.z) > 0.0000001 }
        func project(_ point:CGPoint) -> CGPoint {
            let v = matrix*SIMD4(point.x,point.y,0,1)
            let f = lens/max(lens-v.z,lens*0.035)
            return CGPoint(x:(v.x*f).clamped(to:-1e7...1e7),y:(v.y*f).clamped(to:-1e7...1e7))
        }
        func affine(_ m:CGAffineTransform) -> CGAffineTransform {
            let a = project(CGPoint.zero.applying(m))
            let b = project(CGPoint(x:1,y:0).applying(m))
            let c = project(CGPoint(x:0,y:1).applying(m))
            return CGAffineTransform(a:b.x-a.x,b:b.y-a.y,c:c.x-a.x,d:c.y-a.y,tx:a.x,ty:a.y)
        }
        func path(_ glyph:Glyph,transform base:CGAffineTransform) -> CGPath? {
            guard var glyphPath = glyph.path else { return nil }
            var placement = base
            if let face = variation,let source = glyph.source {
                if let variant = CTFontCreatePathForGlyph(face,source.glyph,nil) {
                    let delta = glyphPath.boundingBoxOfPath.midX-variant.boundingBoxOfPath.midX
                    placement = placement.translatedBy(x:delta,y:0)
                    glyphPath = variant
                }
            }
            if !perspective {
                var xform = affine(placement)
                return glyphPath.copy(using:&xform)
            }
            // Flatten in outline space. Transform each vertex with homogeneous
            // division, preserving counters and disconnected contours.
            let outline = glyphPath.flattened(threshold:0.1)
            let result = CGMutablePath()
            outline.applyWithBlock { raw in
                let e = raw.pointee
                func mapped(_ i:Int) -> CGPoint { project(e.points[i].applying(placement)) }
                switch e.type {
                case .moveToPoint:result.move(to:mapped(0))
                case .addLineToPoint:result.addLine(to:mapped(0))
                case .addQuadCurveToPoint:result.addQuadCurve(to:mapped(1),control:mapped(0))
                case .addCurveToPoint:result.addCurve(to:mapped(2),control1:mapped(0),control2:mapped(1))
                case .closeSubpath:result.closeSubpath()
                @unknown default:break
                }
            }
            return result
        }
        mutating func apply(_ effect:GlyphAnimation,strength f:Double,base:RGBA,pivot:CGPoint,
                            size:Double,tracking:Double,vertical:Bool) {
            let a = f*Double.pi/180
            let origin = SIMD3<Double>(pivot.x+effect.pivotX*size,pivot.y-effect.pivotY*size,0)
            let shift = SIMD3(effect.dx+(vertical ? 0:tracking),-effect.dy-(vertical ? tracking:0),effect.dz)*size*f
            let rx = simd_quatd(angle:effect.pitch*a,axis:SIMD3(1,0,0))
            let ry = simd_quatd(angle:effect.yaw*a,axis:SIMD3(0,1,0))
            let rz = simd_quatd(angle:-effect.roll*a,axis:SIMD3(0,0,1))
            var transform = simd_double4x4(rz*ry*rx)
            let sx = (1+(effect.scaleX-1)*f).clamped(to:-100...100)
            let sy = (1+(effect.scaleY-1)*f).clamped(to:-100...100)
            let skew = tan((effect.skew*a).clamped(to:-1.53...1.53))
            transform.columns.1 += transform.columns.0*skew
            transform.columns.0 *= sx;transform.columns.1 *= sy
            let moved = transform*SIMD4(origin,0)
            transform.columns.3 = SIMD4(origin+shift,1)-moved
            matrix = transform*matrix
            opacity *= (1+(effect.opacity-1)*f).clamped(to:0...1)
            let amount = f.clamped(to:0...1)
            if let tint = effect.color {
                let old = color ?? base
                func mix(_ a:Double,_ b:Double) -> Double { a+(b-a)*amount }
                color = RGBA(mix(old.r,tint.r),mix(old.g,tint.g),mix(old.b,tint.b),mix(old.a,tint.a))
            }
            if let border = effect.stroke { stroke = TextStroke(border.color,border.width*amount) }
            if let axis = effect.axis,axis.valid {
                if !effect.fixedMetrics { adjustAdvance = true }
                let value = axes[axis.id] ?? axis.base
                axes[axis.id] = (value+(effect.axisValue-value)*f).clamped(to:axis.lower...axis.upper)
            }
        }
    }

    func glyphTransforms(_ e:TitleElement,layout l:Layout,clock:LetterClock,letters:TextOnPath?) -> [LetterMove] {
        guard let spelling = l.spelling else { return [] }
        var output = l.glyphs.enumerated().map { i,g in
            let center = letters?.map(g.center,bounds:l.bounds).0 ?? g.center
            var move = LetterMove(index:i,center:center,lens:max(1,l.size*12))
            if let k = g.source?.address.span { move.color = e.typography?[k].color }
            return move
        }
        for a in e.animators where a.enabled {
            let count = spelling.counts[a.unit]
            let selector = GlyphSelector(a,count:count,time:clock.time,duration:clock.duration,fps:clock.fps,beat:clock.beat,phase:clock.phase)
            var boxes = [Int:CGRect]()
            if a.groupPivot {
                for (i,glyph) in l.glyphs.enumerated() {
                    guard let k = glyph.source?.address[a.unit] else { continue }
                    let point = CGRect(origin:output[i].center,size:CGSize(width:0.001,height:0.001))
                    boxes[k] = (boxes[k] ?? .null).union(point)
                }
            }
            for i in l.glyphs.indices {
                guard let address = l.glyphs[i].source?.address else { continue }
                let k = address[a.unit]
                let strength = selector.strength(k,line:address.line,word:address.word)
                guard abs(strength) > 1e-8 else { continue }
                let center = boxes[k].map { CGPoint(x:$0.midX,y:$0.midY) } ?? output[i].center
                let gap = a.tracking*(Double(k)-Double(count-1)*0.5)
                output[i].apply(a,strength:strength,base:e.color,pivot:center,size:l.size,tracking:gap,vertical:e.isVertical)
            }
        }
        if e.animators.contains(where:{ $0.enabled && $0.axis != nil }) {
            applyAdvances(&output,layout:l,element:e,letters:letters)
        }
        if output.contains(where:{abs($0.depth)>1e-6}) { output.sort { $0.depth < $1.depth } }
        return output
    }

    private struct VariationKey:Hashable {
        let font:String
        let size:Double
        let axes:[UInt32:Double]
    }
    private func applyAdvances(_ moves:inout [LetterMove],layout l:Layout,element e:TitleElement,letters:TextOnPath?) {
        var variants = [VariationKey:CTFont](),rows = [Int:Double]()
        var extra = [Double](repeating:0,count:moves.count)
        for i in moves.indices where !moves[i].axes.isEmpty {
            guard let source = l.glyphs[i].source else { continue }
            let key = VariationKey(font:CTFontCopyPostScriptName(source.font) as String,
                                   size:CTFontGetSize(source.font),axes:moves[i].axes)
            let face = variants[key] ?? VariableType.face(source.font,key.axes)
            variants[key] = face
            moves[i].variation = face
            if moves[i].adjustAdvance && !e.isVertical {
                var glyph = source.glyph
                let before = CTFontGetAdvancesForGlyphs(source.font,.horizontal,&glyph,nil,1)
                let after = CTFontGetAdvancesForGlyphs(face,.horizontal,&glyph,nil,1)
                extra[i] = after-before
                rows[l.glyphs[i].line,default:0] += extra[i]
            }
        }
        guard !rows.isEmpty else { return }
        var accumulated = [Int:Double]()
        for i in moves.indices {
            let glyph = l.glyphs[i]
            guard let total = rows[glyph.line] else { continue }
            let offset:Double = switch e.align { case .left:0;case .center:total/2;case .right:total }
            let dx = accumulated[glyph.line,default:0]+extra[i]*0.5-offset
            accumulated[glyph.line,default:0] += extra[i]
            if let letters {
                let p = CGPoint(x:glyph.center.x+dx,y:glyph.center.y)
                let mapped = letters.map(p,bounds:l.bounds).0
                moves[i].matrix.columns.3.x += mapped.x-moves[i].center.x
                moves[i].matrix.columns.3.y += mapped.y-moves[i].center.y
            } else { moves[i].matrix.columns.3.x += dx }
        }
    }
}
