import CoreImage
import CoreImage.CIFilterBuiltins
import KomaCore
import Vision

extension Modulation.Channel {
    var property:AnimProperty {
        switch self { case .x:.x; case .y:.y; case .angle:.rotation; case .scale:.scale; case .opacity:.opacity; case .blur:.blur; case .draw:.draw }
    }
}

/// Only referenced sources enter the lookup tables. Cutting a source in two preserves
/// its logical layer key, so material on both sides remains connected.
struct LayerIndex {
    private var sources:[UUID:[Clip]] = [:]
    private var selfReferences:[UUID:Clip] = [:]
    private(set) var programs:[UUID:LinkProgram] = [:]
    private var hidden:[UUID:[Range<Int>]] = [:]
    private var compiled:[UUID:[(Modulation.Channel,MotionExpression)]] = [:]
    private var routes:[UUID:MeasuredRoute] = [:]
    private(set) var flow:[UUID:[Int]] = [:]
    private let canvas:CGSize
    init(_ visible:[Track],size:CGSize) {
        canvas = size
        var wanted = Set<UUID>()
        for t in visible { for c in t.clips where c.isEnabled {
            guard let rig = c.composite else { continue }
            if let ctl = rig.controls,!ctl.bindings.isEmpty {
                programs[c.id] = LinkProgram(ctl.bindings)
                if ctl.bindings.contains(where:{ $0.source == nil && $0.delay != 0 }) { selfReferences[c.id] = c }
            }
            if let motion = rig.route { routes[c.id] = motion.path.route(in:size) }
            wanted.formUnion(rig.links)
            if let graph = rig.graph,graph.enabled {
                flow[c.id] = try? graph.order()
                for id in graph.concealed { hidden[id,default:[]].append(c.range) }
            }
            for id in rig.keyer?.concealed ?? [] { hidden[id,default:[]].append(c.range) }
            if let mask = rig.matte,mask.hideSource { hidden[mask.source,default:[]].append(c.range) }
            for f in rig.formulas {
                if let e = try? MotionExpression(f.source) { compiled[c.id,default:[]].append((f.channel,e)) }
            }
        } }
        if !wanted.isEmpty {
            for t in visible { for c in t.clips where c.isEnabled && wanted.contains(c.layerKey) {
                sources[c.layerKey,default:[]].append(c)
            } }
        }
    }
    func original(_ id:UUID) -> Clip? { selfReferences[id] }
    func nearest(_ key:UUID,at frame:Double) -> Clip? {
        func distance(_ c:Clip) -> Double { max(Double(c.start)-frame,frame-Double(c.end-1)) }
        return sources[key]?.min { distance($0) < distance($1) }
    }
    func clip(_ key:UUID,at frame:Double) -> Clip? {
        sources[key]?.first { Double($0.start) <= frame && frame < Double($0.end) }
    }
    func concealed(_ c:Clip,at frame:Double) -> Bool {
        !hidden.isEmpty && hidden[c.layerKey]?.contains(where: { $0.contains(Int(frame.rounded(.down))) }) == true
    }
    func letters(_ c:Clip,local:Double,rate:FrameRate,size:CGSize) -> TextOnPath? {
        guard let motion = c.composite?.route,motion.mode == .letters,let line = routes[c.id] else { return nil }
        return TextOnPath(drawing:line,geometry:canvas,size:size,motion:motion,t:c.designTime(local,fps:rate))
    }
    func motion(_ base:Clip,plan:RenderPlan,frame:Double) -> Clip {
        guard compiled[base.id] != nil || routes[base.id] != nil else { return base }
        let local = frame - Double(base.start), fps = plan.project.fps
        var c = base
        for (channel,program) in compiled[base.id] ?? [] {
            let value = base.value(channel.property,atLocal:local)
            let new = program.evaluate(value:value,time:base.designTime(local,fps:fps),fps:fps,duration:Double(base.signalDuration)/Double(fps),
                                      beat:plan.pulse(frame/Double(fps)),phase:plan.beatPhase(frame/Double(fps)))
            c.keyframes[channel.property.rawValue] = nil
            c.setBase(channel.property,new.clamped(to:channel.limits))
        }
        if let route = base.composite?.route, route.mode == .move, let curve = routes[base.id] {
            let t = base.designTime(local,fps:fps)
            let v = curve.sample(route.position(at:t))
            let x = v.point.x/canvas.width - 0.5
            let y = v.point.y/canvas.height - 0.5
            func adjust(_ property:AnimProperty,_ by:Double) {
                let value = c.value(property,atLocal:local)+by
                c.keyframes[property.rawValue] = nil
                c.setBase(property,value)
            }
            adjust(.x,x); adjust(.y,y)
            if route.oriented {
                let reverse = route.position(at:t+0.001) < route.position(at:t-0.001) || (route.to < route.from && route.loop == .once)
                adjust(.rotation,v.angle * 180 / .pi + (reverse ? 180 : 0))
            }
        }
        return c
    }
}

/// The lifetime is one frame. Multiple consumers of a matte or plate read the
/// same lazy image, even through nested reference chains.
final class LayerSamples {
    var images:[UUID:CIImage] = [:]
    var empty:Set<UUID> = []
    var stack:Set<UUID> = []
}

extension FrameRenderer {
    func layer(_ original: Clip,_ plan: RenderPlan,_ frame: Double,_ size: CGSize,_ source: Source,
               asMatte:Bool = false,depth:Int = 0,samples:LayerSamples = LayerSamples(),backdrop:CIImage? = nil) -> CIImage? {
        guard depth <= 16, asMatte || !plan.layers.concealed(original,at:frame) else { return nil }
        let c = plan.layers.driven(original,plan:plan,frame:frame)
        guard var image = rawLayer(c,plan,frame,size,source,backdrop:backdrop) else { return nil }
        guard let rig = c.composite else { return gradeLayer(image,c,plan,frame,size) }
        let rect = CGRect(origin:.zero,size:size)
        if rig.shutter > 0 {
            func xform(_ f:Double) -> CGAffineTransform {
                localTransform(plan.layers.driven(original,plan:plan,frame:f),f,plan.project.fps,size)
            }
            let inv = xform(frame).inverted()
            let step = rig.shutter/4
            let images = (-2...2).map { i -> CIImage in
                let m = inv.concatenating(xform(frame+Double(i)*step))
                return image.transformed(by:m).cropped(to:rect)
            }
            if let k = Kernels.kernel("motionAverage") as? CIColorKernel { image = k.apply(extent:rect,arguments:images) ?? image }
        }
        if let parent = rig.parent {
            let chain = parentTransform(parent,plan,frame,size,depth:0)
            image = image.transformed(by:chain).cropped(to:rect)
        }
        func referenced(_ id:UUID) -> CIImage? {
            guard let linked = plan.layers.clip(id,at:frame) else { return nil }
            if let known = samples.images[linked.id] { return known }
            if samples.empty.contains(linked.id) || !samples.stack.insert(linked.id).inserted { return nil }
            let result = layer(linked,plan,frame,size,source,asMatte:true,depth:depth+1,samples:samples)
            samples.stack.remove(linked.id)
            if let result { samples.images[linked.id] = result } else { samples.empty.insert(linked.id) }
            return result
        }
        if let lens = rig.lens,lens.enabled {
            image = lensPass(image,lens,time:c.designTime(frame-Double(c.start),fps:plan.project.fps),size:size)
        }
        if let key = rig.keyer,key.enabled {
            let time = c.designTime(frame-Double(c.start),fps:plan.project.fps)
            image = screenKey(image,key,time:time,size:size,reference:referenced)
            if key.view != .output { return image.cropped(to:rect) }
        }
        image = regionPass(gradeLayer(image,c,plan,frame,size),c,plan,frame,size)
        if let graph = rig.graph,let order = plan.layers.flow[c.id] {
            image = composite(image,graph,order:order,time:c.designTime(frame-Double(c.start),fps:plan.project.fps),
                              size:size,reference:referenced)
        }
        if let paint = rig.paint,paint.enabled {
            image = paintPass(image,paint,time:c.designTime(frame-Double(c.start),fps:plan.project.fps),
                              size:size,regions:rig.regions,reference:referenced)
        }
        if let mesh = rig.pins {
            image = PinRenderer.apply(image,mesh,time:c.designTime(frame-Double(c.start),fps:plan.project.fps),size:size)
        }
        if let portrait = rig.portrait,portrait.enabled {
            image = portraitPass(image,portrait,time:c.designTime(frame-Double(c.start),fps:plan.project.fps),size:size)
        }
        if let mask = rig.matte {
            let key = referenced(mask.source) ?? CIImage(color:.clear).cropped(to:rect)
            if let kernel = Kernels.kernel("layerMatte") as? CIColorKernel {
                let y = mask.mode == .luma || mask.mode == .inverseLuma
                image = kernel.apply(extent:rect,arguments:[image,key,y ? 1.0 : 0.0, mask.mode.inverted ? 1.0 : 0.0]) ?? image
            }
        }
        return image.cropped(to:rect)
    }

    private func localTransform(_ c:Clip,_ frame:Double,_ fps:FrameRate,_ size:CGSize,onlyPosition:Bool = false) -> CGAffineTransform {
        let f = frame-Double(c.start)
        let a = AnimationMath.layer(c,local:f,fps:fps)
        let dx = c.value(.x,atLocal:f)*size.width+a.dx*min(size.width,size.height)
        let dy = -c.value(.y,atLocal:f)*size.height-(a.dy+a.rise)*min(size.width,size.height)
        if onlyPosition { return CGAffineTransform(translationX:dx,y:dy) }
        let center = c.cell.rect(in:size)
        let magnification = (a.scale*c.value(.scale,atLocal:f)).clamped(to:0.001...100)
        return CGAffineTransform(translationX:dx+center.midX,y:dy+center.midY)
            .rotated(by:-(a.rotation+c.value(.rotation,atLocal:f)) * .pi/180)
            .scaledBy(x:magnification,y:magnification).translatedBy(x:-center.midX,y:-center.midY)
    }
    private func parentTransform(_ link:RigLink,_ plan:RenderPlan,_ frame:Double,_ size:CGSize,depth:Int) -> CGAffineTransform {
        guard depth < 16,let base = plan.layers.clip(link.source,at:frame) else { return .identity }
        let fps = plan.project.fps
        let c = plan.layers.driven(base,plan:plan,frame:frame)
        if link.relation == .track || link.relation == .center {
            guard let target = c.composite?.regions.first(where: { $0.id == link.region }) ?? c.composite?.regions.first else { return .identity }
            let t = c.designTime(frame-Double(c.start),fps:fps)
            let a = target.path.value(at:t).bounds.rect(in:size)
            let b = link.relation == .center ? CGRect(origin:.zero,size:size) : target.path.value(at:0).bounds.rect(in:size)
            return CGAffineTransform(translationX:a.midX-b.midX,y:a.midY-b.midY)
        }
        let m = localTransform(c,frame,fps,size,onlyPosition:link.relation == .position)
        guard let parent = c.composite?.parent else { return m }
        return m.concatenating(parentTransform(parent,plan,frame,size,depth:depth+1))
    }

    func regionPass(_ input:CIImage,_ clip:Clip,_ plan:RenderPlan,_ frame:Double,_ size:CGSize) -> CIImage {
        guard let rig = clip.composite else { return input }
        var image = input
        let rect = CGRect(origin:.zero,size:size), unit = min(size.width,size.height)
        let t = clip.designTime(frame-Double(clip.start),fps:plan.project.fps)
        if let warp = rig.warp {
            let p = warp.value(at:t).points
            if p.count == 4 {
                func corner(_ i:Int) -> CIVector { CIVector(x:p[i].x*size.width,y:(1-p[i].y)*size.height) }
                image = image.cropped(to:rect).applyingFilter("CIPerspectiveTransform",parameters:[
                    "inputTopLeft":corner(0),"inputTopRight":corner(1),"inputBottomRight":corner(2),"inputBottomLeft":corner(3)
                ]).cropped(to:rect)
            }
        }
        for region in rig.regions where region.enabled {
            let shape = region.path.value(at:t)
            guard let mask = regionMask(shape,image,size,feather:region.feather,expand:region.expand,edits:region,time:t) else { continue }
            let clear = CIImage(color:.clear).cropped(to:rect)
            func merge(_ inside:CIImage,_ outside:CIImage) -> CIImage {
                let a = region.inverse ? outside : inside, b = region.inverse ? inside : outside
                return a.applyingFilter("CIBlendWithMask",parameters:["inputBackgroundImage":b,"inputMaskImage":mask]).cropped(to:rect)
            }
            switch region.mode {
            case .keep: image = merge(image,clear)
            case .erase: image = merge(clear,image)
            case .blur:
                let blurred = image.clampedToExtent().applyingGaussianBlur(sigma:max(0.5,region.amount*unit*0.065))
                image = merge(blurred,image)
            case .pixelate:
                let mosaic = image.clampedToExtent().applyingFilter("CIPixellate",parameters:["inputScale":max(2,region.amount*unit*0.08)])
                image = merge(mosaic,image)
            case .patch:
                let patch = image.clampedToExtent().transformed(by:CGAffineTransform(translationX:-size.width*region.patchX,y:size.height*region.patchY))
                image = merge(patch,image)
            case .fill:
                // Normalised convolution at three spatial scales. Pixels inside the
                // removed region cannot contribute to their own replacement.
                let clean = merge(clear,image)
                let b = shape.bounds.rect(in:size), radius = max(2,min(max(b.width,b.height)*0.40,unit*0.45))
                let k = min(1,320/max(size.width,size.height))
                let light = clean.transformed(by:CGAffineTransform(scaleX:k,y:k),highQualityDownsample:true)
                func pass(_ factor:Double) -> CIImage {
                    light.clampedToExtent().applyingGaussianBlur(sigma:max(1,k*radius*factor))
                        .transformed(by:CGAffineTransform(scaleX:1/k,y:1/k)).cropped(to:rect)
                }
                if let fill = Kernels.kernel("surroundFill") as? CIColorKernel,
                   let patch = fill.apply(extent:rect,arguments:[pass(0.075),pass(0.32),pass(1.3),image]) {
                    image = merge(patch,image)
                }
            case .darken,.light:
                let exposure = (region.mode == .darken ? -1 : 1)*region.amount*3
                image = merge(image.applyingFilter("CIExposureAdjust",parameters:["inputEV":exposure]),image)
            case .grayscale:
                image = merge(image.applyingFilter("CIColorControls",parameters:["inputSaturation":1-region.amount]),image)
            }
        }
        let repeatLayer = rig.repeatLayer
        if repeatLayer.copies > 1 {
            let original = image
            for index in 1..<min(64,repeatLayer.copies) {
                let n = Double(index), scale = pow(repeatLayer.scale,n).clamped(to:0.001...128)
                let m = CGAffineTransform(translationX:rect.midX+size.width*n*repeatLayer.dx,y:rect.midY-size.height*n*repeatLayer.dy)
                    .rotated(by:-n*repeatLayer.rotation * .pi/180).scaledBy(x:scale,y:scale).translatedBy(x:-rect.midX,y:-rect.midY)
                let copy = original.transformed(by:m).applyingFilter("CIColorMatrix",parameters:["inputAVector":CIVector(x:0,y:0,z:0,w:pow(repeatLayer.opacity,n))])
                image = copy.composited(over:image).cropped(to:rect)
            }
        }
        return image
    }
}
