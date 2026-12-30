import CoreImage
import Foundation
import KomaCore
import Metal
import MetalKit

/// 3D の各物体を同じ深度バッファに描く。プレビュー・静止画・書き出しともに
/// この透過レイヤーを FrameRenderer で通常の映像に重ねる。
public final class Studio3D: @unchecked Sendable {
    public static let shared = Studio3D()
    private var engine: Engine?
    public private(set) var failure: String?

    private init() {
        do { engine = try Engine() }
        catch { failure = "3D を初期化できません。\(error.localizedDescription)" }
    }

    func image(_ scene: Scene3D, clip: Clip, size: CGSize, local: Double, fps: FrameRate, pulse: Double) -> CIImage? {
        engine?.render(scene, clip: clip, size: size, local: local, fps: fps, pulse: pulse)
    }

    private final class Engine {
        let device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState
        let depth: MTLDepthStencilState
        let shadowPipeline: MTLRenderPipelineState
        let transparentPipeline:MTLRenderPipelineState
        let readDepth:MTLDepthStencilState
        let loader:MTKTextureLoader
        let white:MTLTexture
        private var shadowBuffer:MTLTexture?
        private var dummyDepth:MTLTexture?
        private let maps = NSCache<NSString,Map>()
        private final class Map {
            let data:Data
            let image:MTLTexture
            init(_ data:Data,_ image:MTLTexture) { self.data = data; self.image = image }
        }
        let samples: Int
        private let cache = NSCache<NSString, Buffer>()
        private let lock = NSLock()
        private var helperTextures: (color: MTLTexture?, depth: MTLTexture)?
        private final class Buffer {
            let vertices: MTLBuffer
            var count: Int { vertices.length / 32 }
            let input:Data?
            let coords:Data?
            var skin:MTLBuffer?
            var targets:MTLBuffer?
            var weights:Data?
            var deltas:Data?
            init(_ buffer:MTLBuffer,input:Data?,coords:Data?) { vertices = buffer; self.input = input; self.coords = coords }
        }

        init() throws {
            guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw ExportError.failed("Metal を利用できません。") }
            device = d; queue = q
            let lib = try d.makeLibrary(source: Studio3D.source, options: nil)
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: "studioVertex")
            p.fragmentFunction = lib.makeFunction(name: "studioFragment")
            p.colorAttachments[0].pixelFormat = .bgra8Unorm
            p.depthAttachmentPixelFormat = .depth32Float
            samples = d.supportsTextureSampleCount(4) ? 4 : 1
            p.rasterSampleCount = samples
            pipeline = try d.makeRenderPipelineState(descriptor:p)
            let color = p.colorAttachments[0]!
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one; color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            transparentPipeline = try d.makeRenderPipelineState(descriptor:p)
            let sp = MTLRenderPipelineDescriptor()
            sp.vertexFunction = lib.makeFunction(name:"castVertex")
            sp.fragmentFunction = lib.makeFunction(name:"castFragment")
            sp.depthAttachmentPixelFormat = .depth32Float
            shadowPipeline = try d.makeRenderPipelineState(descriptor:sp)
            loader = MTKTextureLoader(device:d)
            let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:1,height:1,mipmapped:false)
            wd.usage = .shaderRead; wd.storageMode = .shared
            guard let fallback = d.makeTexture(descriptor:wd) else { throw ExportError.failed("材質用メモリを確保できません。") }
            var pixel:UInt32 = 0xFFFFFFFF
            fallback.replace(region:MTLRegionMake2D(0,0,1,1),mipmapLevel:0,withBytes:&pixel,bytesPerRow:4)
            white = fallback; maps.totalCostLimit = 128 * 1024 * 1024
            let z = MTLDepthStencilDescriptor()
            z.depthCompareFunction = .less; z.isDepthWriteEnabled = true
            guard let ds = d.makeDepthStencilState(descriptor: z) else { throw ExportError.failed("深度バッファが利用できません。") }
            depth = ds
            z.isDepthWriteEnabled = false
            guard let zread = d.makeDepthStencilState(descriptor:z) else { throw ExportError.failed("半透明の深度判定を準備できません。") }
            readDepth = zread
            cache.totalCostLimit = 80 * 1024 * 1024
        }

        private func buffer(for model: Model3D) -> Buffer? {
            let key = model.kind == .obj ? "obj/\(model.id)" : model.kind.rawValue
            if let b = cache.object(forKey: key as NSString), b.input == model.mesh?.vertices, b.coords == model.mesh?.textureCoordinates,
               b.weights == model.animation?.influences, b.deltas == model.animation?.morphs { return b }
            func make(_ bytes: UnsafeRawBufferPointer) -> MTLBuffer? {
                guard let head = bytes.baseAddress, bytes.count > 0 else { return nil }
                return device.makeBuffer(bytes: head, length: bytes.count, options: .storageModeShared)
            }
            let data: MTLBuffer?
            if model.kind == .obj,let mesh = model.mesh {
                if let coords = mesh.textureCoordinates,coords.count == mesh.vertices.count/4 {
                    var packed = mesh.vertices
                    packed.withUnsafeMutableBytes { raw in
                        coords.withUnsafeBytes { tex in
                            for i in 0..<(tex.count/4) {
                                raw.storeBytes(of:tex.loadUnaligned(fromByteOffset:4*i,as:Float.self),toByteOffset:16*i+12,as:Float.self)
                            }
                        }
                    }
                    data = packed.withUnsafeBytes(make)
                } else { data = mesh.vertices.withUnsafeBytes(make) }
            }
            else { data = MeshGeometry.vertices(model.kind).withUnsafeBytes(make) }
            guard let data else { return nil }
            let b = Buffer(data,input:model.mesh?.vertices,coords:model.mesh?.textureCoordinates)
            if let motion = model.animation {
                guard (try? motion.validate(vertices:b.count)) != nil else { return nil }
                b.weights = motion.influences;b.deltas = motion.morphs
                if let bytes = b.weights {
                    guard let v = bytes.withUnsafeBytes(make) else { return nil }
                    b.skin = v
                }
                if let bytes = b.deltas {
                    guard let v = bytes.withUnsafeBytes(make) else { return nil }
                    b.targets = v
                }
            }
            let extras = (b.weights?.count ?? 0)+(b.deltas?.count ?? 0)
            cache.setObject(b, forKey: key as NSString, cost: data.length + (b.input?.count ?? 0) + extras*2)
            return b
        }

        private func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, sampleCount: Int, read: Bool) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            desc.usage = read ? [.renderTarget, .shaderRead] : [.renderTarget]
            desc.sampleCount = sampleCount
            if sampleCount > 1 { desc.textureType = .type2DMultisample }
            desc.storageMode = !read && device.supportsFamily(.apple4) ? .memoryless : .private
            return device.makeTexture(descriptor: desc)
        }

        private func sample(_ data:Data?,_ key:String) -> MTLTexture? {
            guard let data else { return nil }
            if let hit = maps.object(forKey:key as NSString),hit.data == data { return hit.image }
            guard (try? ModelImport.checkedTexture(data)) != nil,
                  let image = try? loader.newTexture(data:data,options:[.SRGB:false,.generateMipmaps:true,.origin:MTKTextureLoader.Origin.topLeft]) else { return nil }
            maps.setObject(Map(data,image),forKey:key as NSString,cost:image.allocatedSize+data.count)
            return image
        }
        private struct Draw {
            var mesh:Buffer
            var params:[SIMD4<Float>]
            var images:[MTLTexture]
            var pose:MTLBuffer?
            var count:Int
            var wire:Bool
            var floor:Bool
            var translucent:Bool
            var distance:Float
        }
        private func encode(_ calls:[Draw],into enc:MTLRenderCommandEncoder,shadow:Bool,depthMap:MTLTexture?,lens:SIMD2<Float> = .zero,lights:[SIMD4<Float>] = []) {
            enc.setRenderPipelineState(shadow ? shadowPipeline : pipeline)
            enc.setDepthStencilState(depth)
            if shadow { enc.setDepthBias(0.0002,slopeScale:1.3,clamp:0.002) }
            else {
                enc.setFragmentTexture(depthMap,index:4)
                lights.withUnsafeBytes { bytes in
                    if let p = bytes.baseAddress,bytes.count > 0 { enc.setFragmentBytes(p,length:bytes.count,index:2) }
                }
            }
            var blending = false
            for item in calls where !shadow || !item.floor {
                if !shadow && blending != item.translucent {
                    blending = item.translucent
                    enc.setRenderPipelineState(blending ? transparentPipeline:pipeline)
                    enc.setDepthStencilState(blending ? readDepth:depth)
                }
                enc.setVertexBuffer(item.mesh.vertices,offset:0,index:0)
                enc.setVertexBuffer(item.pose ?? item.mesh.vertices,offset:0,index:2)
                enc.setVertexBuffer(item.mesh.skin ?? item.mesh.vertices,offset:0,index:3)
                enc.setVertexBuffer(item.mesh.targets ?? item.mesh.vertices,offset:0,index:4)
                enc.setTriangleFillMode(item.wire && !shadow ? .lines : .fill)
                var params = item.params
                params[13].x = lens.x; params[13].y = lens.y
                params.withUnsafeBytes { bytes in
                    enc.setVertexBytes(bytes.baseAddress!,length:bytes.count,index:1)
                    enc.setFragmentBytes(bytes.baseAddress!,length:bytes.count,index:1)
                }
                for (i,t) in item.images.enumerated() { enc.setFragmentTexture(t,index:i >= 4 ? i+1:i) }
                enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:item.mesh.count,instanceCount:item.count)
            }
            enc.endEncoding()
        }

        func render(_ s: Scene3D, clip: Clip, size: CGSize, local: Double, fps: FrameRate, pulse: Double) -> CIImage? {
            let w = Int(size.width),h = Int(size.height)
            guard w > 0,h > 0,!s.models.isEmpty else { return nil }
            lock.lock(); defer { lock.unlock() }
            guard let command = queue.makeCommandBuffer() else { return nil }
            if helperTextures?.depth.width != w || helperTextures?.depth.height != h {
                guard let depth = texture(.depth32Float,w,h,sampleCount:samples,read:false) else { return nil }
                let ms = samples > 1 ? texture(.bgra8Unorm,w,h,sampleCount:samples,read:false) : nil
                guard samples == 1 || ms != nil else { return nil }
                helperTextures = (ms,depth)
            }
            let stage = s.stage, rad = Double.pi/180
            let short = min(size.width,size.height),time = clip.designTime(local,fps:fps)
            func value(_ p:AnimProperty) -> Double { clip.value(p,atLocal:local) }
            func vector(_ a:Double,_ b:Double,_ c:Double,_ d:Double = 0) -> SIMD4<Float> {
                func bounded(_ n:Double) -> Float { n.isFinite ? Float(n.clamped(to:-1e8...1e8)) : 0 }
                return .init(bounded(a),bounded(b),bounded(c),bounded(d))
            }
            let zoom = 1+0.16*pulse*s.bpmResponse
            let camera = vector(value(.orbit)*rad,value(.tilt)*rad,value(.distance).clamped(to:1.1...40),tan(s.fieldOfView.clamped(to:15...100)*0.5*rad))
            let screen = vector(short/size.width,short/size.height,zoom,stage.orthographic ? 1:0)
            let light = vector(value(.lightAngle)*rad,s.lightHeight*rad,s.intensity.clamped(to:0...6),stage.shadows ? stage.opacity.clamped(to:0...1):0)
            let key = vector(s.lightColor.r,s.lightColor.g,s.lightColor.b,stage.softness)
            let focus = vector(stage.targetX,stage.targetY,stage.targetZ,stage.focus.clamped(to:0.1...50))
            let fill = vector(stage.fillAngle*rad,stage.fillHeight*rad,stage.fill,stage.floorY)
            let fillColor = vector(stage.fillColor.r,stage.fillColor.g,stage.fillColor.b)
            let env = sample(stage.environment,"sky/\(clip.id)")
            let view = StageView(s,time:time,camera:camera,screen:screen,focus:focus)
            var calls = [Draw]()
            func append(_ o:Model3D,floor:Bool) {
                guard let mesh = buffer(for:o) else { return }
                let mat = o.surface
                let pos = vector(o.x,o.y,o.z,o.scale.clamped(to:0.0001...100))
                let rotation = vector(o.pitch*rad,(o.yaw+o.spin*time)*rad,o.roll*rad,mat.wire ? 1:0)
                let tint = vector(o.tint.r,o.tint.g,o.tint.b,o.tint.a)
                let surface = vector(o.metal.clamped(to:0...1),o.roughness.clamped(to:0.03...1),s.ambient,s.rim)
                let color = sample(mat.base,"color/\(o.id)")
                let normal = sample(mat.normal,"normal/\(o.id)")
                let orm = sample(mat.material,"orm/\(o.id)")
                let flags = vector(o.mesh?.textureCoordinates == nil ? 0:1,normal == nil ? 0:1,orm == nil ? 0:1,floor ? (stage.ground == .shadow ? 2:1):0)
                let texture = vector(mat.tile,mat.threshold,mat.emission,env == nil ? 0:stage.reflection)
                let optics = vector(0,0,stage.environmentAngle*rad,0)
                let p = o.particles
                let particle = vector(time,p == nil ? 0 : (p?.life ?? 1),p?.velocity ?? 0,(p?.cone ?? 0)*rad)
                let motion = vector(p?.gravity ?? 0,(p?.spin ?? 0)*rad,p?.radius ?? 0,Double(p?.seed ?? 0))
                let forces = p?.forces ?? ParticleEmitter.Forces()
                let wind = vector(forces.windX,forces.windZ,forces.drag,forces.turbulence)
                let bounce = vector(forces.collision ? 1:0,forces.restitution.clamped(to:0...1),forces.friction.clamped(to:0...1))
                let burst = vector(p?.burst == true ? 1:0,forces.start,forces.oneShot ? 1:0)
                let details = mat.details
                let emission = sample(details.emissive,"emissive/\(o.id)")
                let occlusion = sample(details.occlusion,"occlusion/\(o.id)")
                let options = vector(details.unlit ? 1:0,details.blend ? 1:0,details.normalScale,details.occlusionStrength.clamped(to:0...1))
                let glow = vector(details.glow.r,details.glow.g,details.glow.b,details.power)
                let effects = vector(details.separateAO || details.occlusion != nil ? 1:0,0,0)
                var pose:MTLBuffer?
                var rig = SIMD4<Float>.zero
                if let action = o.animation {
                    guard let state = action.sampled(at:time), let palette = state.palette.withUnsafeBytes({ bytes -> MTLBuffer? in
                        guard let head = bytes.baseAddress else { return nil }
                        return device.makeBuffer(bytes:head,length:bytes.count,options:.storageModeShared)
                    }) else { return }
                    pose = palette
                    rig = SIMD4(Float(action.vertexGroups),Float(state.joints),Float(state.weights.count),Float(mesh.count))
                }
                var params = [view.camera,view.screen,pos,rotation,tint,surface,light,key,view.focus,fill,fillColor,flags,texture,optics,particle,motion,burst,rig]
                params += view.basis
                params += [options,glow,effects,wind,bounce]
                let images = [color ?? white,normal ?? white,orm ?? white,env ?? white,emission ?? white,occlusion ?? white]
                let count = (p?.count ?? 1).clamped(to:1...min(2000,max(1,12000000/mesh.count)))
                calls.append(Draw(mesh:mesh,params:params,images:images,pose:pose,count:count,wire:mat.wire,floor:floor,translucent:details.blend,distance:view.depth(pos)))
            }
            for model in s.models { append(model.sample(at:time),floor:false) }
            if stage.ground != .none {
                var floor = Model3D(.cube); floor.tint = stage.groundColor; floor.metal = 0.02; floor.roughness = 0.84
                append(floor,floor:true)
            }
            if calls.contains(where: { $0.translucent }) {
                calls.sort { a,b in
                    if a.translucent != b.translucent { return !a.translucent }
                    return a.translucent && a.distance > b.distance
                }
            }
            if dummyDepth == nil { dummyDepth = texture(.depth32Float,1,1,sampleCount:1,read:true) }
            if stage.shadows {
                if shadowBuffer == nil { shadowBuffer = texture(.depth32Float,1536,1536,sampleCount:1,read:true) }
                guard let shadowBuffer else { return nil }
                let pass = MTLRenderPassDescriptor()
                pass.depthAttachment.texture = shadowBuffer; pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .store; pass.depthAttachment.clearDepth = 1
                guard let caster = command.makeRenderCommandEncoder(descriptor:pass) else { return nil }
                encode(calls,into:caster,shadow:true,depthMap:nil)
            }
            let lensSamples = view.aperture > 0.0001 && !view.orthographic ? 7 : 1
            var frames = [MTLTexture]()
            for i in 0..<lensSamples {
                guard let output = texture(.bgra8Unorm,w,h,sampleCount:1,read:true) else { return nil }
                let pass = MTLRenderPassDescriptor()
                pass.depthAttachment.texture = helperTextures?.depth
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .dontCare; pass.depthAttachment.clearDepth = 1
                let color = pass.colorAttachments[0]!
                color.texture = helperTextures?.color ?? output
                color.clearColor = MTLClearColorMake(0,0,0,0); color.loadAction = .clear
                color.storeAction = samples > 1 ? .multisampleResolve : .store
                if samples > 1 { color.resolveTexture = output }
                guard let enc = command.makeRenderCommandEncoder(descriptor:pass) else { return nil }
                let angle = Float(i)*Float.pi/3, radius = i == 0 ? 0:Float(view.aperture)
                let jitter = SIMD2(cos(angle)*radius,sin(angle)*radius)
                encode(calls,into:enc,shadow:false,depthMap:stage.shadows ? shadowBuffer : dummyDepth,lens:jitter,lights:view.lights)
                frames.append(output)
            }
            command.commit(); command.waitUntilCompleted()
            guard command.status == .completed else { return nil }
            var result:CIImage?
            for (i,output) in frames.enumerated() {
                guard let image = CIImage(mtlTexture:output,options:[.colorSpace:ColorSpaces.srgb])?.oriented(.downMirrored) else { return nil }
                if let current = result {
                    result = current.applyingFilter("CIDissolveTransition",parameters:["inputTargetImage":image,"inputTime":1.0/Double(i+1)])
                } else { result = image }
            }
            return result
        }
    }
}
