import CoreGraphics
import CoreImage
import Foundation
import KomaCore

struct TextOnPath {
    let drawing:MeasuredRoute
    let geometry:CGSize
    let size:CGSize
    let motion:MotionRoute
    let t:Double
    func map(_ center:CGPoint,bounds:CGRect) -> (CGPoint,Double) {
        let sx = size.width/geometry.width, sy = size.height/geometry.height
        var progress = motion.position(at:t)+(center.x-bounds.midX)*motion.spread/max(1,sx*drawing.length)
        if motion.path.closed { progress -= floor(progress) }
        // Open paths extend along the first and last tangents so letters can
        // enter from offscreen without bunching up at the end.
        let sample = drawing.sample(progress)
        let a = sample.angle
        let dx = (progress-progress.clamped(to:0...1))*drawing.length
        let x = (sample.point.x+cos(a)*dx)*sx-size.width/2
        let y = size.height/2-(sample.point.y+sin(a)*dx)*sy
        let offset = center.y-bounds.midY
        let p = CGPoint(x:x+sin(a)*offset,y:y+cos(a)*offset)
        return (p,motion.oriented ? -a : 0)
    }
}

enum VectorRenderer {
    static func render(_ art:VectorArtwork,_ g:GraphicSpec,size:CGSize,time:Double,p:Double,response:Double) -> CIImage? {
        PixelBuffers.draw(Int(size.width),Int(size.height)) { ctx in
            let unit = min(size.width,size.height)
            ctx.translateBy(x:size.width/2,y:size.height/2)
            ctx.rotate(by:-time*g.spin * .pi/180)
            let zoom = 1+response*0.14
            ctx.scaleBy(x:zoom,y:-zoom)
            ctx.translateBy(x:-size.width/2,y:-size.height/2)
            for (i,shape) in art.shapes.enumerated() where shape.opacity > 0 {
                let fraction = art.sequential ? (p*Double(art.shapes.count)-Double(i)).clamped(to:0...1) : p
                guard fraction > 0 || !art.drawFill else { continue }
                ctx.saveGState()
                if shape.fill.a > 0 || shape.gradient != nil {
                    let path = CGMutablePath()
                    for part in shape.paths { path.addPath(part.contour.path(size:size,closed:part.closed)) }
                    ctx.setFillColor(shape.fill.cgColor)
                    ctx.setAlpha(shape.opacity*(art.drawFill ? fraction : 1))
                    ctx.addPath(path)
                    let rule:CGPathFillRule = shape.evenOdd ? .evenOdd : .winding
                    if let g = shape.gradient,let ramp = CGGradient(colorsSpace:ColorSpaces.srgb,colors:g.colors.map(\.cgColor) as CFArray,locations:g.stops.map { CGFloat($0) }) {
                        let b = path.boundingBoxOfPath
                        let from = CGPoint(x:b.minX+b.width*g.x1,y:b.minY+b.height*g.y1)
                        let to = CGPoint(x:b.minX+b.width*g.x2,y:b.minY+b.height*g.y2)
                        ctx.saveGState()
                        ctx.clip(using:rule)
                        ctx.drawLinearGradient(ramp,start:from,end:to,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
                        ctx.restoreGState()
                    } else { ctx.fillPath(using:rule) }
                }
                if shape.width > 0,shape.stroke.a > 0,fraction > 0 {
                    let path = CGMutablePath()
                    let finish = art.trimStart + art.trimLength*fraction
                    for part in shape.paths {
                        if art.trimStart == 0 && finish == 1 { path.addPath(part.contour.path(size:size,closed:part.closed)) }
                        else {
                            let line = part.route(in:size)
                            line.append(to:path,from:art.trimStart,to:min(1,finish))
                            if finish > 1 { line.append(to:path,from:0,to:finish-1) }
                        }
                    }
                    ctx.setAlpha(shape.opacity)
                    ctx.setLineCap(shape.round ? .round : .butt)
                    ctx.setLineJoin(shape.round ? .round : .miter)
                    ctx.setLineWidth(unit*shape.width);ctx.setStrokeColor(shape.stroke.cgColor)
                    if shape.dash > 0 {
                        let d = max(0.5,shape.dash*unit)
                        ctx.setLineDash(phase:(time*art.march*unit).truncatingRemainder(dividingBy:2*d),lengths:[d,d])
                    }
                    ctx.addPath(path);ctx.strokePath()
                }
                ctx.restoreGState()
            }
        }
    }
}

