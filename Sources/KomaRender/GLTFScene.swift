import Foundation
import KomaCore
import simd

/// glTF 2.0 / GLB. Read only sibling files under the chosen directory, data URIs and
/// the BIN chunk. No network requests. Validate counts and byte ranges before access.
struct GLTFScene: Decodable {
    struct Asset:Decodable { let version:String }
    struct Buffer:Decodable { let uri:String?, byteLength:Int }
    struct View:Decodable { let buffer:Int,byteLength:Int,byteOffset:Int?,byteStride:Int? }
    struct Accessor:Decodable {
        let bufferView:Int?,byteOffset:Int?,componentType:Int,count:Int,type:String,normalized:Bool?
        let sparse:Sparse?
        struct Sparse:Decodable {
            struct Indices:Decodable { let bufferView:Int,byteOffset:Int?,componentType:Int }
            struct Values:Decodable { let bufferView:Int,byteOffset:Int? }
            let count:Int,indices:Indices,values:Values
        }
    }
    struct Node:Decodable {
        let camera:Int?,extensions:LightNode?
        let mesh:Int?,name:String?,children:[Int]?,matrix:[Float]?,translation:[Float]?,scale:[Float]?,rotation:[Float]?,skin:Int?,weights:[Float]?
    }
    struct Scene:Decodable { let nodes:[Int]? }
    struct Mesh:Decodable { let name:String?,primitives:[Part],weights:[Float]?,extras:MorphNames? }
    struct Part:Decodable { let attributes:[String:Int],indices:Int?,material:Int?,mode:Int?,targets:[[String:Int]]? }
    struct Image:Decodable { let uri:String?,bufferView:Int? }
    struct Texture:Decodable { let source:Int? }
    struct TextureRef:Decodable { let index:Int,texCoord:Int?,scale:Double?,strength:Double? }
    struct MaterialExtensions:Decodable {
        struct Unlit:Decodable {}
        struct Emissive:Decodable { let emissiveStrength:Double }
        let KHR_materials_unlit:Unlit?,KHR_materials_emissive_strength:Emissive?
    }
    struct Material:Decodable {
        let extensions:MaterialExtensions?,occlusionTexture:TextureRef?,emissiveTexture:TextureRef?
        let pbrMetallicRoughness:PBR?,normalTexture:TextureRef?,alphaMode:String?,alphaCutoff:Double?,emissiveFactor:[Double]?
        struct PBR:Decodable { let baseColorFactor:[Double]?,metallicFactor:Double?,roughnessFactor:Double?,baseColorTexture:TextureRef?,metallicRoughnessTexture:TextureRef? }
    }
    let asset:Asset,scene:Int?,scenes:[Scene]?,nodes:[Node]?,meshes:[Mesh]?,buffers:[Buffer]?,bufferViews:[View]?,accessors:[Accessor]?
    let materials:[Material]?,images:[Image]?,textures:[Texture]?,extensionsRequired:[String]?
    let animations:[Animation]?,skins:[Skin]?
    let cameras:[Camera]?,extensions:DocumentExtensions?

    static let invalid = StudioError("glTF の構造、参照先、バッファの長さを確認してください。")
    static func read(_ url:URL) throws -> ModelImport.Result {
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        var bin:Data?,json:Data?
        if url.pathExtension.lowercased() == "glb" {
            func word(_ offset:Int) -> Int {
                data.withUnsafeBytes { Int(UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:offset,as:UInt32.self))) }
            }
            guard data.count >= 20,word(0) == 0x46546C67,word(4) == 2,word(8) == data.count else { throw invalid }
            var pos = 12
            while pos <= data.count-8 {
                let n = word(pos),type = word(pos+4)
                pos += 8
                guard n <= data.count-pos,n%4 == 0 else { throw invalid }
                if type == 0x4E4F534A { guard json == nil else { throw invalid }; json = data.subdata(in:pos..<(pos+n)) }
                if type == 0x004E4942 { guard bin == nil else { throw invalid }; bin = data.subdata(in:pos..<(pos+n)) }
                pos += n
            }
            guard pos == data.count else { throw invalid }
        } else { json = data }
        guard let json,let file = try? JSONDecoder().decode(GLTFScene.self,from:json),file.asset.version == "2.0" else { throw invalid }
        if let unsupported = file.extensionsRequired?.filter({ !["KHR_materials_unlit","KHR_lights_punctual","KHR_materials_emissive_strength"].contains($0) }),!unsupported.isEmpty {
            throw StudioError("必須の拡張 \(unsupported.joined(separator:", ")) が非対応です。圧縮なしの glTF 2.0 に変換してください。")
        }
        var decoder = Loader(doc:file,root:url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL)
        for (i,b) in (file.buffers ?? []).enumerated() {
            let bytes:Data
            if let ref = b.uri { bytes = try decoder.resource(ref) }
            else if i == 0,let bin { bytes = bin }
            else { throw invalid }
            guard b.byteLength >= 0,b.byteLength <= bytes.count else { throw invalid }
            decoder.buffers.append(bytes)
        }
        return try decoder.decode()
    }

    struct Stream {
        let data:Data,offset:Int,stride:Int,count:Int,components:Int,kind:Int,normalized:Bool
        func value(_ index:Int,_ k:Int) -> Float {
            let pos = offset+index*stride
            return data.withUnsafeBytes { bytes -> Float in
                switch kind {
                case 5120:
                    let i = Float(bytes.loadUnaligned(fromByteOffset:pos+k,as:Int8.self))
                    return normalized ? max(-1,i/127) : i
                case 5121:
                    let i = Float(bytes[pos+k]); return normalized ? i/255 : i
                case 5122:
                    let i = Float(Int16(littleEndian:bytes.loadUnaligned(fromByteOffset:pos+k*2,as:Int16.self)))
                    return normalized ? max(-1,i/32767) : i
                case 5123:
                    let i = Float(UInt16(littleEndian:bytes.loadUnaligned(fromByteOffset:pos+k*2,as:UInt16.self)))
                    return normalized ? i/65535 : i
                case 5125: return Float(UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:pos+k*4,as:UInt32.self)))
                default: return Float(bitPattern:UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:pos+k*4,as:UInt32.self)))
                }
            }
        }
        func vector(_ i:Int) -> SIMD3<Float> { SIMD3(value(i,0),value(i,1),value(i,2)) }
    }
    struct Loader {
        let group = UUID()
        var parents = [Int:Int]()
        var durations = [Double]()
        var animationBytes = 128*1024*1024
        var expanded = [Int:Stream]()
        var expansionBytes = 128*1024*1024
        let doc:GLTFScene,root:URL
        var buffers:[Data] = []
        var textures:[Int:Data] = [:]
        var remaining = 160*1024*1024
        var batch = MeshBatch()
        var visits = 0
        var fixtures = [StageFixture]()
        var textureBudget = 64*1024*1024
        mutating func resource(_ ref:String) throws -> Data {
            let d:Data
            if ref.hasPrefix("data:") {
                guard let i = ref.firstIndex(of:","), ref[..<i].hasSuffix(";base64"),
                      let decoded = Data(base64Encoded:String(ref[ref.index(after:i)...])) else { throw invalid }
                d = decoded
            } else {
                guard let name = ref.removingPercentEncoding,!name.contains(":"),!name.hasPrefix("/"),!name.contains("\0"), !name.isEmpty else { throw invalid }
                let file = root.appendingPathComponent(name).standardizedFileURL.resolvingSymlinksInPath()
                guard file.path.hasPrefix(root.path+"/") else { throw StudioError("glTF が選択フォルダーの外を参照しています。素材を同じフォルダーに集めてください。") }
                let info = try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
                guard info.isRegularFile == true,let n = info.fileSize,n <= remaining else { throw invalid }
                d = try Data(contentsOf:file,options:.mappedIfSafe)
            }
            guard d.count <= remaining else { throw invalid }
            remaining -= d.count
            return d
        }
        func view(_ i:Int) throws -> (Data,Int,Int,Int?) {
            guard let views = doc.bufferViews,let definitions = doc.buffers,views.indices.contains(i) else { throw invalid }
            let v = views[i],offset = v.byteOffset ?? 0
            guard buffers.indices.contains(v.buffer),offset >= 0,v.byteLength > 0,
                  offset <= definitions[v.buffer].byteLength,v.byteLength <= definitions[v.buffer].byteLength-offset else { throw invalid }
            return (buffers[v.buffer],offset,v.byteLength,v.byteStride)
        }
        mutating func stream(_ i:Int,dim:Int,indices:Bool = true) throws -> Stream {
            guard let accessors = doc.accessors,accessors.indices.contains(i) else { throw invalid }
            let a = accessors[i]
            let base = a.byteOffset ?? 0
            let width:Int
            switch a.componentType {
            case 5120,5121: width = 1
            case 5122,5123: width = 2
            case 5125,5126: width = 4
            default: throw invalid
            }
            let size = dim*width
            guard a.type == (dim == 1 ? "SCALAR" : dim == 16 ? "MAT4" : "VEC\(dim)"),
                  (1...2_000_000).contains(a.count),base >= 0 else { throw invalid }
            if dim == 1 && indices && (![5121,5123,5125].contains(a.componentType) || a.normalized == true) { throw invalid }
            if let cached = expanded[i] { return cached }
            func result(_ data:Data,_ pos:Int,_ step:Int) -> Stream {
                Stream(data:data,offset:pos,stride:step,count:a.count,components:dim,kind:a.componentType,normalized:a.normalized ?? false)
            }
            var original:Stream?
            if let ref = a.bufferView {
                let (data,offset,n,stride) = try view(ref)
                let step = stride ?? size
                guard (size...252).contains(step),base <= n,(a.count-1)*step+size <= n-base else { throw invalid }
                let raw = result(data,offset+base,step)
                if a.sparse == nil { return raw }
                original = raw
            } else if base != 0 { throw invalid }
            // Omitted base data represents all zeros. Repack interleaved base
            // elements first, then replace exactly the indicated elements.
            let bytes = size*a.count
            guard bytes <= expansionBytes else { throw StudioError("glTF のスパース配列が展開後に 128 MB を超えます。") }
            expansionBytes -= bytes
            var packed = Data(count:bytes)
            if let raw = original {
                raw.data.withUnsafeBytes { src in
                    packed.withUnsafeMutableBytes { dst in
                        for j in 0..<a.count {
                            let p = raw.offset+j*raw.stride
                            dst[j*size..<(j*size+size)].copyBytes(from:src[p..<(p+size)])
                        }
                    }
                }
            }
            if let s = a.sparse {
                guard s.count > 0,s.count <= a.count,[5121,5123,5125].contains(s.indices.componentType) else { throw invalid }
                let w = s.indices.componentType == 5121 ? 1 : s.indices.componentType == 5123 ? 2 : 4
                let (keys,k0,kn,ks) = try view(s.indices.bufferView)
                let (values,v0,vn,vs) = try view(s.values.bufferView)
                let k = s.indices.byteOffset ?? 0,v = s.values.byteOffset ?? 0
                guard ks == nil,vs == nil,k >= 0,v >= 0,k <= kn-s.count*w,v <= vn-s.count*size else { throw invalid }
                let key = Stream(data:keys,offset:k0+k,stride:w,count:s.count,components:1,kind:s.indices.componentType,normalized:false)
                try values.withUnsafeBytes { src in
                    try packed.withUnsafeMutableBytes { dst in
                        var previous = -1
                        for j in 0..<s.count {
                            let index = Int(key.value(j,0)),p = v0+v+j*size
                            guard index > previous,index < a.count else { throw invalid }
                            previous = index
                            let q = index*size
                            dst[q..<(q+size)].copyBytes(from:src[p..<(p+size)])
                        }
                    }
                }
            }
            let output = result(packed,0,size)
            expanded[i] = output
            return output
        }
        mutating func texture(_ ref:TextureRef?) throws -> Data? {
            guard let ref else { return nil }
            guard (ref.texCoord ?? 0) == 0,let tex = doc.textures,tex.indices.contains(ref.index),
                  let k = tex[ref.index].source,let list = doc.images,list.indices.contains(k) else { throw invalid }
            if let known = textures[k] { return known }
            let image = list[k],data:Data
            if let uri = image.uri { data = try resource(uri) }
            else if let index = image.bufferView {
                let (src,start,length,_) = try view(index); data = src.subdata(in:start..<(start+length))
            } else { throw invalid }
            let checked = try ModelImport.checkedTexture(data)
            textures[k] = checked
            return checked
        }
        mutating func material(_ index:Int?,part:inout MeshBatch.Part) throws {
            guard let index else { return }
            guard let list = doc.materials,list.indices.contains(index) else { throw invalid }
            let m = list[index],pbr = m.pbrMetallicRoughness
            let f = pbr?.baseColorFactor ?? [1,1,1,1]
            guard f.count == 4,f.allSatisfy({ (0...1).contains($0) }) else { throw invalid }
            part.tint = RGBA(pow(f[0],1/2.2),pow(f[1],1/2.2),pow(f[2],1/2.2),f[3])
            part.metal = pbr?.metallicFactor ?? 1; part.rough = pbr?.roughnessFactor ?? 1
            part.surface.base = try texture(pbr?.baseColorTexture)
            part.surface.normal = try texture(m.normalTexture)
            part.surface.material = try texture(pbr?.metallicRoughnessTexture)
            var detail = SurfaceMaps.Details()
            detail.separateAO = true
            detail.unlit = m.extensions?.KHR_materials_unlit != nil
            detail.emissive = try texture(m.emissiveTexture)
            detail.occlusion = try texture(m.occlusionTexture)
            detail.occlusionStrength = m.occlusionTexture?.strength ?? 1
            detail.normalScale = m.normalTexture?.scale ?? 1
            let e = m.emissiveFactor ?? [0,0,0]
            guard e.count == 3,e.allSatisfy({(0...1).contains($0)}) else { throw invalid }
            detail.glow = RGBA(e[0],e[1],e[2])
            detail.power = m.extensions?.KHR_materials_emissive_strength?.emissiveStrength ?? 1
            for d in [part.surface.base,part.surface.normal,part.surface.material,detail.emissive,detail.occlusion] { textureBudget -= d?.count ?? 0 }
            guard textureBudget >= 0 else { throw StudioError("テクスチャの合計を 64 MB 以下にしてください。") }
            if m.alphaMode == "MASK" { part.surface.threshold = m.alphaCutoff ?? 0.5 }
            detail.blend = m.alphaMode == "BLEND"
            part.surface.details = detail
        }
        mutating func mesh(_ index:Int,_ world:simd_float4x4,label:String?,node:Int? = nil) throws {
            guard let meshes = doc.meshes,meshes.indices.contains(index) else { throw invalid }
            let mesh = meshes[index],xform = VertexTransform(world)
            for prim in mesh.primitives {
                guard let p = prim.attributes["POSITION"] else { throw invalid }
                let pos = try stream(p,dim:3)
                let normal = try prim.attributes["NORMAL"].map { try stream($0,dim:3) }
                let uv = try prim.attributes["TEXCOORD_0"].map { try stream($0,dim:2) }
                let order = try prim.indices.map { try stream($0,dim:1) }
                let n = order?.count ?? pos.count, mode = prim.mode ?? 4
                guard (normal?.count ?? pos.count) == pos.count,(uv?.count ?? pos.count) == pos.count,
                      n >= 3, n <= ObjectMesh.maxTriangles*3 else { throw invalid }
                var chunk = MeshBatch.Part(name:label ?? mesh.name ?? "glTF \(index+1)")
                try material(prim.material,part:&chunk)
                func point(_ j:Int) throws -> ShapeVertex {
                    let i = order.map { Int($0.value(j,0)) } ?? j
                    guard i >= 0,i < pos.count else { throw invalid }
                    var point = xform.point(pos.vector(i),normal?.vector(i),uv.map { SIMD2($0.value(i,0),$0.value(i,1)) })
                    if node != nil { point.original = i }
                    return point
                }
                switch mode {
                case 4:
                    guard n%3 == 0 else { throw invalid }
                    for i in stride(from:0,to:n,by:3) { try chunk.face(point(i),point(i+1),point(i+2)) }
                case 5:
                    for i in 2..<n { try chunk.face(point(i%2 == 0 ? i-2 : i-1),point(i%2 == 0 ? i-1 : i-2),point(i)) }
                case 6:
                    for i in 2..<n { try chunk.face(point(0),point(i-1),point(i)) }
                default: batch.notes.append("点と線を省きました。")
                }
                if let node { try bindMotion(node,mesh:mesh,primitive:prim,base:xform,count:pos.count,part:&chunk) }
                chunk.sources = []
                try batch.append(chunk)
            }
        }
        func matrix(_ n:Node) throws -> simd_float4x4 {
            if let a = n.matrix {
                guard a.count == 16 else { throw invalid }
                func col(_ k:Int) -> SIMD4<Float> { SIMD4(a[k],a[k+1],a[k+2],a[k+3]) }
                return simd_float4x4(columns:(col(0),col(4),col(8),col(12)))
            }
            let p = n.translation ?? [0,0,0],s = n.scale ?? [1,1,1],q = n.rotation ?? [0,0,0,1]
            guard p.count == 3,s.count == 3,q.count == 4 else { throw invalid }
            let quat = simd_quatf(ix:q[0],iy:q[1],iz:q[2],r:q[3])
            guard quat.length > 1e-8 else { throw invalid }
            var m = simd_float4x4(quat.normalized)
            m.columns.0 *= s[0]; m.columns.1 *= s[1]; m.columns.2 *= s[2]
            m.columns.3 = SIMD4(p[0],p[1],p[2],1)
            return m
        }
        mutating func node(_ i:Int,parent:simd_float4x4,depth:Int = 0) throws {
            guard let nodes = doc.nodes,nodes.indices.contains(i),depth < 64,visits < 10000 else { throw invalid }
            visits += 1
            let n = nodes[i], world = parent * (try matrix(n))
            if let k = n.mesh { try mesh(k,world,label:n.name,node:i) }
            if n.camera != nil || n.extensions?.KHR_lights_punctual != nil { try addFixtures(index:i,node:n) }
            for child in n.children ?? [] { try node(child,parent:world,depth:depth+1) }
        }
        mutating func decode() throws -> ModelImport.Result {
            try makeTable()
            if let nodes = doc.nodes,!nodes.isEmpty {
                let roots:[Int]
                if let scenes = doc.scenes,!scenes.isEmpty {
                    let selected = doc.scene ?? 0
                    guard scenes.indices.contains(selected) else { throw invalid }
                    roots = scenes[selected].nodes ?? []
                } else {
                    let used = Set(nodes.flatMap { $0.children ?? [] })
                    roots = nodes.indices.filter { !used.contains($0) }
                }
                for i in roots { try node(i,parent:matrix_identity_float4x4) }
            } else {
                for i in (doc.meshes ?? []).indices { try mesh(i,matrix_identity_float4x4,label:nil) }
            }
            let fixturesOnly = batch.parts.isEmpty && !fixtures.isEmpty
            var result = fixturesOnly ? ModelImport.Result(models:[],notes:batch.notes):try batch.finish()
            if !fixtures.isEmpty {
                let (center,radius) = fixturesOnly ? (SIMD3<Float>.zero,Float(1)):try batch.normalization()
                var set = StageRig()
                for var fixture in fixtures {
                    fixture.imported?.reference = SIMD4(center,radius)
                    if fixture.kind == .orthographic { fixture.pose.halfHeight /= Double(radius) }
                    if fixture.kind == .point || fixture.kind == .spot {
                        fixture.pose.intensity /= Double(radius)*Double(radius)
                        fixture.pose.range /= Double(radius)
                    }
                    if fixture.imported?.actions.isEmpty == true {
                        fixture.pose = fixture.worldPose(at:0,models:[])
                        fixture.imported = nil
                    }
                    set.items.append(fixture)
                }
                try set.validate()
                result.fixtures = set.items
            }
            return result
        }
    }
}
