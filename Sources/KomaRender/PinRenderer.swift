import CoreImage
import Metal
import KomaCore
import simd

/// Render forward triangles rather than searching for an inverse warp. Folds
/// can overlap and the animator can choose which surface comes to the front.
/// Texture coordinates and sample values stay in Core Image's working space.
private final class PinGeometry:NSObject {
    let rect:CGRect
    let surface:PinMesh.Surface
    init(_ surface:PinMesh.Surface,_ rect:CGRect) { self.surface = surface;self.rect = rect }
    func transform(_ r:CGRect) -> SIMD4<Float> {
        SIMD4(Float(rect.width/r.width),Float(rect.height/r.height),
              Float((rect.minX-r.minX)/r.width),Float((r.maxY-rect.maxY)/r.height))
    }
}

private final class PinProcessor:CIImageProcessorKernel {
    override class func roi(forInput input:Int32,arguments:[String:Any]?,outputRect:CGRect) -> CGRect {
        (arguments?["geometry"] as? PinGeometry)?.rect ?? outputRect
    }
    override class func formatForInput(at input:Int32) -> CIFormat { .RGBAh }
    override class var outputFormat:CIFormat { .RGBAh }
    override class func process(with inputs:[CIImageProcessorInput]?,arguments:[String:Any]?,output:CIImageProcessorOutput) throws {
        guard let g = arguments?["geometry"] as? PinGeometry,let input = inputs?.first else {
            throw StudioError("変形の元画面を取得できません。")
        }
        if let buffer = output.metalCommandBuffer,let src = input.metalTexture,let dst = output.metalTexture {
            try draw(g,buffer,src,dst,input.region,output.region)
        } else {
            rasterize(g,input,output)
        }
    }

    private static let lock = NSLock()
    private static var cache:[UInt64:MTLRenderPipelineState] = [:]
    private class func pipeline(_ device:MTLDevice) throws -> MTLRenderPipelineState {
        lock.lock();defer { lock.unlock() }
        if let cached = cache[device.registryID] { return cached }
        let library = try device.makeLibrary(source:"""
        #include <metal_stdlib>
        using namespace metal;
        struct WarpPixel { float4 location [[position]]; float2 tex; };
        vertex WarpPixel warpVertex(uint index [[vertex_id]],device const float4 *grid [[buffer(0)]],
                                    constant float4& input [[buffer(1)]],constant float4& output [[buffer(2)]]) {
            float4 p = grid[index];
            float2 dest = p.xy*output.xy + output.zw;
            return { float4(dest*float2(2,-2) + float2(-1,1),0,1), p.zw*input.xy + input.zw };
        }
        fragment half4 warpFragment(WarpPixel p [[stage_in]],texture2d<half> source [[texture(0)]]) {
            constexpr sampler samplePixel(coord::normalized, address::clamp_to_edge, filter::linear);
            return source.sample(samplePixel,p.tex);
        }
        """,options:nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name:"warpVertex")
        d.fragmentFunction = library.makeFunction(name:"warpFragment")
        let c = d.colorAttachments[0]!
        c.pixelFormat = .rgba16Float
        c.isBlendingEnabled = true;c.sourceRGBBlendFactor = .one;c.sourceAlphaBlendFactor = .one
        c.destinationRGBBlendFactor = .oneMinusSourceAlpha;c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let pipeline = try device.makeRenderPipelineState(descriptor:d)
        cache[device.registryID] = pipeline
        return pipeline
    }
    private class func draw(_ g:PinGeometry,_ buffer:MTLCommandBuffer,_ src:MTLTexture,_ dst:MTLTexture,
                            _ input:CGRect,_ output:CGRect) throws {
        let d = buffer.device
        let state = try pipeline(d)
        func data<T>(_ values:[T]) -> MTLBuffer? {
            values.withUnsafeBytes { bytes in
                guard let p = bytes.baseAddress else { return nil }
                return d.makeBuffer(bytes:p,length:bytes.count,options:.storageModeShared)
            }
        }
        let direct = dst.usage.contains(.renderTarget) || dst.usage == .unknown
        let target:MTLTexture?
        if direct { target = dst }
        else {
            let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:dst.width,height:dst.height,mipmapped:false)
            spec.storageMode = .private;spec.usage = .renderTarget
            target = d.makeTexture(descriptor:spec)
        }
        guard let target,let vertices = data(g.surface.vertices),let indices = data(g.surface.indices) else {
            throw StudioError("変形用の描画メモリが不足しています。")
        }
        let pass = MTLRenderPassDescriptor(),bounds = g.rect.intersection(output)
        let c = pass.colorAttachments[0]!
        c.texture = target;c.loadAction = .clear;c.storeAction = .store;c.clearColor = MTLClearColorMake(0,0,0,0)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { throw StudioError("変形処理を開始できません。") }
        if !bounds.isEmpty {
            var inp = g.transform(input),out = g.transform(output)
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(vertices,offset:0,index:0)
            encoder.setVertexBytes(&inp,length:16,index:1)
            encoder.setVertexBytes(&out,length:16,index:2)
            encoder.setFragmentTexture(src,index:0)
            encoder.setScissorRect(MTLScissorRect(x:Int(bounds.minX-output.minX),y:Int(output.maxY-bounds.maxY),
                                                 width:Int(bounds.width),height:Int(bounds.height)))
            encoder.drawIndexedPrimitives(type:.triangle,indexCount:g.surface.indices.count,indexType:.uint32,indexBuffer:indices,indexBufferOffset:0)
        }
        encoder.endEncoding()
        if !direct {
            guard let blit = buffer.makeBlitCommandEncoder() else { throw StudioError("変形した画像を転送できません。") }
            blit.copy(from:target,to:dst);blit.endEncoding()
        }
    }


    // Core Image also supplies CPU-only contexts (including some print paths).
    // Use a consistent top-left inclusion rule to avoid double-blending seams.
    private class func rasterize(_ g:PinGeometry,_ src:CIImageProcessorInput,_ dst:CIImageProcessorOutput) {
        typealias Pixel = SIMD4<Float16>
        typealias V = SIMD2<Float>
        let inRect = src.region,out = dst.region
        let origin = V(Float(g.rect.minX-out.minX),Float(out.maxY-g.rect.maxY))
        let srcOrigin = V(Float(g.rect.minX-inRect.minX),Float(inRect.maxY-g.rect.maxY))
        let scale = V(Float(g.rect.width),Float(g.rect.height))
        let srcWidth = Int(inRect.width),srcHeight = Int(inRect.height)
        let dest = dst.baseAddress,base = src.baseAddress,row = dst.bytesPerRow,bytes = src.bytesPerRow
        for y in 0..<Int(out.height) { memset(dest+y*row,0,Int(out.width)*8) }
        let r = g.rect.intersection(out)
        guard !r.isEmpty else { return }
        let x0 = Int(r.minX-out.minX),x1 = Int(r.maxX-out.minX)
        let y0 = Int(out.maxY-r.maxY),y1 = Int(out.maxY-r.minY)
        func at(_ x:Int,_ y:Int)->SIMD4<Float> {
            let p = base+y.clamped(to:0...(srcHeight-1))*bytes+x.clamped(to:0...(srcWidth-1))*8
            return SIMD4<Float>(p.load(as:Pixel.self))
        }
        func read(_ p:V) -> SIMD4<Float> {
            let uv = p*scale+srcOrigin-0.5
            let x = Int(floor(uv.x)),y = Int(floor(uv.y))
            let a = uv.x-Float(x),b = uv.y-Float(y)
            let top = at(x,y)*(1-a)+at(x+1,y)*a
            let bot = at(x,y+1)*(1-a)+at(x+1,y+1)*a
            return top*(1-b)+bot*b
        }
        let vertices = g.surface.vertices.map { p in (V(p.x,p.y)*scale+origin,V(p.z,p.w)) }
        func edge(_ a:V,_ b:V)->Float { a.x*b.y-a.y*b.x }
        func inside(_ d:Float,_ s:V) -> Bool { d>0 || (d == 0 && (s.y>0 || (s.y == 0 && s.x<0))) }
        let indices = g.surface.indices
        for i in stride(from:0,to:indices.count,by:3) {
            let (a,u) = vertices[Int(indices[i])],(b,v) = vertices[Int(indices[i+1])],(c,w) = vertices[Int(indices[i+2])]
            let ab = b-a,bc = c-b,ca = a-c
            let area = edge(ab,c-a),sign:Float = area<0 ? -1:1
            if abs(area)<1e-7 { continue }
            let left = max(x0,Int(floor(min(a.x,b.x,c.x)))),right = min(x1,Int(ceil(max(a.x,b.x,c.x))))
            let top = max(y0,Int(floor(min(a.y,b.y,c.y)))),bottom = min(y1,Int(ceil(max(a.y,b.y,c.y))))
            if left>=right || top>=bottom { continue }
            for y in top..<bottom { for x in left..<right {
                let p = V(Float(x)+0.5,Float(y)+0.5)
                let s = edge(bc,p-b),t = edge(ca,p-c),q = edge(ab,p-a)
                if !inside(s*sign,bc*sign) || !inside(t*sign,ca*sign) || !inside(q*sign,ab*sign) { continue }
                let color = read((u*s+v*t+w*q)/area)
                let address = dest+y*row+x*8
                let old = SIMD4<Float>(address.load(as:Pixel.self))
                address.storeBytes(of:Pixel(color+old*(1-color.w)),as:Pixel.self)
            } }
        }
    }
}

enum PinRenderer {
    static func apply(_ input:CIImage,_ mesh:PinMesh,time:Double,size:CGSize) -> CIImage {
        guard mesh.enabled,!mesh.pins.isEmpty,mesh.strength.sample(time) != 0 else { return input }
        let rect = CGRect(origin:.zero,size:size).integral
        let g = PinGeometry(mesh.surface(size:size,time:time),rect)
        return (try? PinProcessor.apply(withExtent:rect,inputs:[input.cropped(to:rect)],arguments:["geometry":g])) ?? input
    }
}
