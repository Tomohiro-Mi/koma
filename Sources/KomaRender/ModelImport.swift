import Foundation
import ImageIO
import KomaCore
import ModelIO
import simd

/// Importers flatten scene hierarchy into world-space meshes. Group normalization
/// preserves the positions and relative scales of every material primitive.
public enum ModelImport {
    public struct Result:Sendable {
        public var models:[Model3D]
        public var notes:[String]
        public var fixtures:[StageFixture] = []
        public var triangles:Int { models.reduce(0) { $0+($1.mesh?.triangleCount ?? 0) } }
    }
    public static let extensions = ["glb","gltf","usdz","obj","stl","ply"]
    public static func read(_ url:URL) throws -> Result {
        let kind = url.pathExtension.lowercased()
        guard extensions.contains(kind),url.isFileURL else { throw StudioError("この 3D 形式は対応していません。") }
        let bytes = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        guard bytes.isRegularFile == true,let count = bytes.fileSize,count < 128*1024*1024 else { throw StudioError("128 MB 未満の 3D 素材を指定してください。") }
        if kind == "stl" { return try stl(url) }
        if kind == "ply",let header = String(data:try Data(contentsOf:url,options:.mappedIfSafe).prefix(64),encoding:.utf8),header.contains("format ascii") { return try ply(url) }
        if kind == "obj" {
            let mesh = try ObjectMesh(url:url)
            return Result(models:[Model3D(.obj,mesh:mesh)],notes:["OBJ は形状・法線・UV を読み込みます。テクスチャは「3D スタジオ」で指定できます。"])
        }
        if kind == "glb" || kind == "gltf" { return try GLTFScene.read(url) }
        return try modelIO(url)
    }
    /// Reject deceptively large images before they reach Metal.
    public static func checkedTexture(_ d:Data) throws -> Data {
        guard d.count <= 32*1024*1024,
              let src = CGImageSourceCreateWithData(d as CFData,nil),CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,let h = props[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(w),(1...8192).contains(h),w*h <= 20_000_000 else {
            throw StudioError("32 MB・2,000 万画素以内のテクスチャを使用してください。")
        }
        return d
    }
    static func modelIO(_ url:URL) throws -> Result {
        let asset = MDLAsset(url:url)
        guard let objects = asset.childObjects(of:MDLMesh.self) as? [MDLMesh],!objects.isEmpty else { throw StudioError("ファイルに読み取れる 3D 形状がありません。") }
        var batch = MeshBatch()
        for mesh in objects {
            guard mesh.vertexCount <= 2_000_000,
                  let positions = mesh.vertexAttributeData(forAttributeNamed:MDLVertexAttributePosition,as:.float3),
                  let submeshes = mesh.submeshes as? [MDLSubmesh] else { continue }
            let normals = mesh.vertexAttributeData(forAttributeNamed:MDLVertexAttributeNormal,as:.float3)
            let coords = mesh.vertexAttributeData(forAttributeNamed:MDLVertexAttributeTextureCoordinate,as:.float2)
            let matrix = MDLTransform.globalTransform(with:mesh,atTime:asset.startTime)
            let transform = VertexTransform(matrix)
            func vector(_ d:MDLVertexAttributeData,_ i:Int,_ n:Int) -> Float {
                d.dataStart.advanced(by:d.stride*i+n*4).loadUnaligned(as:Float.self)
            }
            func vertex(_ i:Int) throws -> ShapeVertex {
                guard i >= 0,i < mesh.vertexCount else { throw StudioError("3D 素材の頂点番号が範囲外です。") }
                func v3(_ d:MDLVertexAttributeData) -> SIMD3<Float> { SIMD3(vector(d,i,0),vector(d,i,1),vector(d,i,2)) }
                let uv = coords.map { SIMD2(vector($0,i,0),1-vector($0,i,1)) }
                return transform.point(v3(positions),normals.map(v3),uv)
            }
            for part in submeshes {
                guard part.geometryType == .triangles || part.geometryType == .quads else {
                    batch.notes.append("三角形・四角形以外の面を省きました。"); continue
                }
                let stride = part.geometryType == .quads ? 4 : 3
                let n = part.indexCount
                guard n > 0,n % stride == 0,n <= 600000 else { throw StudioError("ポリゴンを減らしてください。") }
                let map = part.indexBuffer.map(), ptr = map.bytes
                func index(_ i:Int) throws -> Int {
                    switch part.indexType {
                    case .uInt8:return Int(ptr.loadUnaligned(fromByteOffset:i,as:UInt8.self))
                    case .uInt16:return Int(ptr.loadUnaligned(fromByteOffset:2*i,as:UInt16.self))
                    case .uInt32:return Int(ptr.loadUnaligned(fromByteOffset:4*i,as:UInt32.self))
                    default:throw StudioError("この 3D 素材のインデックス型は非対応です。")
                    }
                }
                var chunk = MeshBatch.Part(name:mesh.name.isEmpty ? url.deletingPathExtension().lastPathComponent : mesh.name)
                if let mat = part.material {
                    if let color = mat.property(with:.baseColor),color.type == .float3 {
                        let a = color.float3Value
                        chunk.tint = RGBA(Double(a.x),Double(a.y),Double(a.z))
                    }
                    if let value = mat.property(with:.metallic),value.type == .float { chunk.metal = Double(value.floatValue) }
                    if let value = mat.property(with:.roughness),value.type == .float { chunk.rough = Double(value.floatValue) }
                }
                try withExtendedLifetime(map) {
                    for i in Swift.stride(from:0,to:n,by:stride) {
                        let a = try vertex(index(i)),b = try vertex(index(i+1)),c = try vertex(index(i+2))
                        try chunk.face(a,b,c)
                        if stride == 4 { try chunk.face(a,c,vertex(index(i+3))) }
                    }
                }
                try batch.append(chunk)
            }
        }
        batch.notes.append("先頭時刻の形状・法線・UV を読み込みました。外部材質やアニメーションは引き継ぎません。")
        return try batch.finish()
    }
}
struct ShapeVertex {
    var p:SIMD3<Float>,n:SIMD3<Float>?,uv:SIMD2<Float>?
    var original:Int?
    init(_ p:SIMD3<Float>,_ n:SIMD3<Float>? = nil,_ uv:SIMD2<Float>? = nil) { self.p = p; self.n = n; self.uv = uv }
}
struct VertexTransform {
    let m:simd_float4x4
    let normal:simd_float3x3
    init(_ matrix:simd_float4x4) {
        m = matrix
        func v(_ a:SIMD4<Float>) -> SIMD3<Float> { .init(a.x,a.y,a.z) }
        let q = simd_float3x3(columns:(v(m.columns.0),v(m.columns.1),v(m.columns.2)))
        normal = abs(q.determinant) > 1e-12 ? q.inverse.transpose : matrix_identity_float3x3
    }
    func point(_ p:SIMD3<Float>,_ n:SIMD3<Float>?,_ uv:SIMD2<Float>?) -> ShapeVertex {
        let v = m * SIMD4(p,1)
        return ShapeVertex(SIMD3(v.x,v.y,v.z),n.map { normal * $0 },uv)
    }
}

struct MeshBatch {
    struct Part {
        var name:String
        var vertices:[SIMD4<Float>] = []
        var sources = [Int]()
        var motion:ModelMotion?
        var uv:[SIMD2<Float>] = []
        var tint = RGBA(hex:"#E0E5EF")
        var metal = 0.15,rough = 0.36
        var surface = SurfaceMaps()
        var low = SIMD3<Float>(repeating:Float.greatestFiniteMagnitude)
        var high = SIMD3<Float>(repeating:-Float.greatestFiniteMagnitude)
        var center:SIMD3<Float> { (low+high)*0.5 }
        var radius:Float {
            var r:Float = 0
            let origin = center
            for i in stride(from:0,to:vertices.count,by:2) {
                let p = vertices[i]
                r = max(r,simd_distance(SIMD3(p.x,p.y,p.z),origin))
            }
            return max(r,1e-10)
        }
        mutating func face(_ a:ShapeVertex,_ b:ShapeVertex,_ c:ShapeVertex) throws {
            guard vertices.count < ObjectMesh.maxTriangles*6 else { throw StudioError("1 つの物体につき三角形 10 万枚までです。") }
            for v in [a,b,c] {
                guard (0..<3).allSatisfy({ abs(v.p[$0]) < 1e10 }) else { throw StudioError("頂点の位置を確認してください。") }
            }
            let cross = simd_cross(b.p-a.p,c.p-a.p)
            guard simd_length_squared(cross) > 1e-24 else { return }
            let fallback = simd_normalize(cross)
            for v in [a,b,c] {
                low = simd_min(low,v.p); high = simd_max(high,v.p)
                let n = v.n.flatMap { simd_length_squared($0) > 0.00001 ? simd_normalize($0) : nil } ?? fallback
                vertices.append(SIMD4(v.p,1)); vertices.append(SIMD4(n,0))
                if let v2 = v.uv { uv.append(v2) }
                if let source = v.original { sources.append(source) }
            }
        }
    }
    var parts:[Part] = []
    var notes:[String] = []
    private var count = 0
    mutating func append(_ p:Part) throws {
        guard !p.vertices.isEmpty else { return }
        count += p.vertices.count/6
        guard parts.count < 256,count <= 400_000 else { throw StudioError("物体 256 個、三角形は合計 40 万枚までです。") }
        parts.append(p)
    }
    func normalization() throws -> (SIMD3<Float>,Float) {
        guard let first = parts.first else { throw StudioError("描画できる三角形がありません。") }
        let low = parts.reduce(first.low) { simd_min($0,$1.low) }, high = parts.reduce(first.high) { simd_max($0,$1.high) }
        let center = (low+high)*0.5
        var outer:Float = 1e-10
        let radii = parts.map(\.radius)
        for (part,r) in zip(parts,radii) { outer = max(outer,simd_distance(part.center,center)+r) }
        guard outer.isFinite,outer > 0 else { throw StudioError("3D モデルの大きさを確認してください。") }
        return (center,outer)
    }
    func finish() throws -> ModelImport.Result {
        let (center,outer) = try normalization()
        let radii = parts.map(\.radius)
        var objects = [Model3D]()
        for (p,radius) in zip(parts,radii) {
            var a = p.vertices
            let local = p.center
            for i in stride(from:0,to:a.count,by:2) {
                let v = a[i]
                a[i] = SIMD4((SIMD3(v.x,v.y,v.z)-local)/radius,1)
            }
            let uv = p.uv.count == a.count/2 ? p.uv : nil
            let mesh = try ObjectMesh(name:p.name,packed:a,uv:uv)
            var model = Model3D(.obj,mesh:mesh)
            model.tint = p.tint; model.metal = p.metal; model.roughness = p.rough
            model.surface = p.surface;model.animation = p.motion
            let pos = (local-center)/outer
            model.x = Double(pos.x); model.y = Double(pos.y); model.z = Double(pos.z)
            model.scale = Double(radius/outer)
            objects.append(model)
        }
        return ModelImport.Result(models:objects,notes:Array(Set(notes)).sorted())
    }
}

extension ModelImport {
    static func stl(_ url:URL) throws -> Result {
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        var p = MeshBatch.Part(name:url.deletingPathExtension().lastPathComponent)
        let err = StudioError("STL の三角形を読み取れません。")
        let n = data.count >= 84 ? data.withUnsafeBytes { Int(UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:80,as:UInt32.self))) } : 0
        if n > 0 && data.count == n*50+84 {
            guard n <= ObjectMesh.maxTriangles else { throw StudioError("三角形 10 万枚までの STL を選んでください。") }
            try data.withUnsafeBytes { bytes in
                func v(_ offset:Int) -> ShapeVertex {
                    func x(_ p:Int) -> Float { Float(bitPattern:UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:p,as:UInt32.self))) }
                    return ShapeVertex(SIMD3(x(offset),x(offset+4),x(offset+8)))
                }
                for i in 0..<n {
                    let a = 84+i*50+12
                    try p.face(v(a),v(a+12),v(a+24))
                }
            }
        } else {
            guard data.count <= 32*1024*1024,let text = String(data:data,encoding:.utf8) else { throw err }
            var tri = [ShapeVertex]()
            for line in text.split(whereSeparator:\.isNewline) {
                let a = line.split(whereSeparator:\.isWhitespace)
                guard a.first?.lowercased() == "vertex" else { continue }
                guard a.count >= 4,let x = Float(a[1]),let y = Float(a[2]),let z = Float(a[3]) else { throw err }
                tri.append(ShapeVertex(SIMD3(x,y,z)))
                if tri.count == 3 { try p.face(tri[0],tri[1],tri[2]); tri.removeAll(keepingCapacity:true) }
            }
            guard tri.isEmpty else { throw err }
        }
        var batch = MeshBatch(); try batch.append(p); return try batch.finish()
    }
    static func ply(_ url:URL) throws -> Result {
        let err = StudioError("PLY の頂点または面データを読み取れません。")
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        guard data.count <= 32*1024*1024,let text = String(data:data,encoding:.utf8) else { throw err }
        let rows = text.split(whereSeparator:\.isNewline)
        var fields = [String](),v = 0,f = 0,start = 0,section = ""
        for (i,line) in rows.enumerated() {
            let a = line.split(whereSeparator:\.isWhitespace)
            if a.first == "end_header" { start = i+1; break }
            if a.first == "element", a.count == 3 {
                section = String(a[1])
                if section == "vertex" { v = Int(a[2]) ?? 0 }
                if section == "face" { f = Int(a[2]) ?? 0 }
            } else if a.first == "property",section == "vertex",let name = a.last { fields.append(String(name)) }
        }
        guard start > 0,(1...500000).contains(v),(1...100000).contains(f),rows.count >= start+v+f,
              let x = fields.firstIndex(of:"x"),let y = fields.firstIndex(of:"y"),let z = fields.firstIndex(of:"z") else { throw err }
        let vertices = try rows[start..<(start+v)].map { line -> ShapeVertex in
            let a = line.split(whereSeparator:\.isWhitespace)
            guard a.count >= fields.count, let px = Float(a[x]),let py = Float(a[y]),let pz = Float(a[z]) else { throw err }
            return ShapeVertex(SIMD3(px,py,pz))
        }
        var p = MeshBatch.Part(name:url.deletingPathExtension().lastPathComponent)
        for line in rows[(start+v)..<(start+v+f)] {
            let a = line.split(whereSeparator:\.isWhitespace).map { Int($0) ?? -1 }
            guard let n = a.first,n >= 3,n < a.count,a[1...n].allSatisfy({ vertices.indices.contains($0) }) else { throw err }
            for i in 3...n { try p.face(vertices[a[1]],vertices[a[i-1]],vertices[a[i]]) }
        }
        var batch = MeshBatch(); try batch.append(p); return try batch.finish()
    }
}
