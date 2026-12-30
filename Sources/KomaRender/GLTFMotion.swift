import Foundation
import KomaCore
import simd

extension GLTFScene {
    struct Animation: Decodable {
        struct Track: Decodable {
            struct Target: Decodable { let node:Int?,path:String }
            let sampler:Int,target:Target
        }
        struct Source: Decodable { let input,output:Int; let interpolation:String? }
        let name:String?
        let channels:[Track]
        let samplers:[Source]
    }
    struct Skin: Decodable { let inverseBindMatrices:Int?,joints:[Int],name:String? }
    struct MorphNames:Decodable {
        let targetNames:[String]?
        private enum Field:String,CodingKey { case targetNames }
        init(from decoder:Decoder) throws {
            // extras may also be a string or custom data unrelated to morphs.
            targetNames = try? decoder.container(keyedBy:Field.self).decode([String].self,forKey:.targetNames)
        }
    }
}

extension GLTFScene.Loader {
    private var malformed:StudioError { StudioError("glTF のアニメーションと関節の対応、または変形データが不正です。") }

    mutating func makeTable() throws {
        guard let nodes = doc.nodes, !nodes.isEmpty else { return }
        guard nodes.count <= 8192,(doc.animations?.count ?? 0) <= 256 else { throw malformed }
        for (i,node) in nodes.enumerated() {
            for child in node.children ?? [] {
                guard nodes.indices.contains(child),parents[child] == nil,child != i else { throw malformed }
                parents[child] = i
            }
        }
        for anim in doc.animations ?? [] {
            guard anim.channels.count <= 32768 else { throw malformed }
            var end:Float = 0
            for sample in anim.samplers {
                let times = try stream(sample.input,dim:1,indices:false)
                guard times.kind == 5126, times.count <= 500000 else { throw malformed }
                let t = times.value(times.count-1,0)
                guard t.isFinite, (0...1e8).contains(t) else { throw malformed }
                end = max(end,t)
            }
            durations.append(Double(end))
        }
    }

    func layout(for index:Int,skin:GLTFScene.Skin?) throws -> ([Int:Int],[ModelMotion.Node]) {
        guard let nodes = doc.nodes else { throw malformed }
        var map = [Int:Int](), ordered = [ModelMotion.Node](), visited = Set<Int>()
        func walk(_ i:Int,_ depth:Int) throws -> Int {
            if let k = map[i] { return k }
            guard depth <= 64,nodes.indices.contains(i),visited.insert(i).inserted else { throw malformed }
            let original = nodes[i]
            let parent = try parents[i].map { try walk($0,depth+1) }
            var n = ModelMotion.Node(original.name ?? "ノード \(i+1)",parent:parent)
            if original.matrix != nil {
                guard original.translation == nil,original.scale == nil,original.rotation == nil else { throw malformed }
                n.matrix = try ModelMotion.Matrix(matrix(original))
            } else {
                let p = original.translation ?? [0,0,0],s = original.scale ?? [1,1,1],q = original.rotation ?? [0,0,0,1]
                guard p.count == 3,s.count == 3,q.count == 4 else { throw malformed }
                n.position = SIMD3(p[0],p[1],p[2]);n.scale = SIMD3(s[0],s[1],s[2]);n.rotation = SIMD4(q[0],q[1],q[2],q[3])
            }
            let j = ordered.count; map[i] = j;ordered.append(n)
            return j
        }
        _ = try walk(index,0)
        for joint in skin?.joints ?? [] { _ = try walk(joint,0) }
        return (map,ordered)
    }

    private mutating func reserveMotion(_ n:Int) throws {
        guard n >= 0, n <= animationBytes else { throw StudioError("展開後の 3D 動作データは 128 MB までです。関節や変形の数を減らしてください。") }
        animationBytes -= n
    }

    mutating func animation(_ n:Int,_ map:[Int:Int],morphs:Int) throws -> [ModelMotion.Take] {
        var result = [ModelMotion.Take]()
        for (i,take) in (doc.animations ?? []).enumerated() {
            var tracks = [ModelMotion.Channel]()
            for channel in take.channels {
                guard let raw = channel.target.node,let idx = map[raw] else { continue }
                guard let property = ModelMotion.Property(rawValue:channel.target.path),
                      take.samplers.indices.contains(channel.sampler) else { throw malformed }
                if property == .weights && raw != n { continue }
                guard property == .weights || doc.nodes?[raw].matrix == nil else { throw malformed }
                let sample = take.samplers[channel.sampler]
                let mode = try sample.interpolation.map { value -> ModelMotion.Mode in
                    guard let v = ModelMotion.Mode(rawValue:value) else { throw malformed }
                    return v
                } ?? .linear
                let dim = property == .rotation ? 4 : property == .weights ? morphs : 3
                let time = try stream(sample.input,dim:1,indices:false)
                let values = try stream(sample.output,dim:property == .weights ? 1 : dim,indices:false)
                guard time.kind == 5126, dim > 0,
                      values.count*values.components == time.count*dim*(mode == .cubic ? 3:1) else { throw malformed }
                try reserveMotion((time.count+values.count*values.components)*4)
                let keys = (0..<time.count).map { time.value($0,0) }
                var buffer = [Float]();buffer.reserveCapacity(values.count*values.components)
                for frame in 0..<values.count {
                    for k in 0..<values.components { buffer.append(values.value(frame,k)) }
                }
                tracks.append(.init(idx,property,mode,times:keys,dimensions:dim,values:buffer))
            }
            result.append(.init(take.name ?? "動作 \(i+1)",duration:durations[i],channels:tracks))
        }
        return result
    }


    private mutating func skin(_ def:GLTFScene.Skin,_ prim:GLTFScene.Part,indices:[Int],count:Int,map:[Int:Int],rig:inout ModelMotion) throws {
        guard !def.joints.isEmpty,def.joints.count <= 512,Set(def.joints).count == def.joints.count else { throw malformed }
        let inv = try def.inverseBindMatrices.map { try stream($0,dim:16) }
        if let inv, inv.kind != 5126 || inv.count < def.joints.count { throw malformed }
        for (k,joint) in def.joints.enumerated() {
            guard let node = map[joint] else { throw malformed }
            var inverse = matrix_identity_float4x4
            if let inv {
                func col(_ n:Int) -> SIMD4<Float> {
                    SIMD4(inv.value(k,n),inv.value(k,n+1),inv.value(k,n+2),inv.value(k,n+3))
                }
                inverse = simd_float4x4(columns:(col(0),col(4),col(8),col(12)))
            }
            rig.joints.append(.init(node:node,inverseBind:inverse))
        }
        var sources = [(GLTFScene.Stream,GLTFScene.Stream)]()
        let groups = (prim.attributes["JOINTS_1"] == nil && prim.attributes["WEIGHTS_1"] == nil) ? 1 : 2
        if prim.attributes["JOINTS_2"] != nil || prim.attributes["WEIGHTS_2"] != nil {
            throw StudioError("glTF の関節は 1 頂点につき 8 本までです。")
        }
        for k in 0..<groups {
            guard let bones = prim.attributes["JOINTS_\(k)"],let factors = prim.attributes["WEIGHTS_\(k)"] else { throw malformed }
            let j = try stream(bones,dim:4),w = try stream(factors,dim:4)
            guard j.count == count,w.count == count,(j.kind == 5121 || j.kind == 5123), !j.normalized,
                  (w.kind == 5126 || (w.normalized && (w.kind == 5121 || w.kind == 5123))) else { throw malformed }
            sources.append((j,w))
        }
        try reserveMotion(indices.count*groups*16)
        var influences = [SIMD4<UInt16>]();influences.reserveCapacity(indices.count*groups*2)
        for i in indices {
            var total:Float = 0
            for (j,w) in sources {
                var ids = SIMD4<UInt16>.zero,values = SIMD4<UInt16>.zero
                for k in 0..<4 {
                    let idx = Int(j.value(i,k)), weight = w.value(i,k)
                    guard def.joints.indices.contains(idx),(0...1.0001).contains(weight) else { throw malformed }
                    ids[k] = UInt16(idx);values[k] = UInt16((min(1,weight)*65535).rounded())
                    total += weight
                }
                influences.append(ids);influences.append(values)
            }
            guard total > 0.0001 else { throw malformed }
        }
        rig.vertexGroups = groups
        rig.influences = influences.withUnsafeBytes { Data($0) }
    }

    mutating func bindMotion(_ index:Int,mesh:GLTFScene.Mesh,primitive:GLTFScene.Part,base:VertexTransform,count:Int,part:inout MeshBatch.Part) throws {
        guard let nodes = doc.nodes,nodes.indices.contains(index),!part.vertices.isEmpty else { return }
        let root = nodes[index], deltas = primitive.targets ?? []
        guard root.skin != nil || !deltas.isEmpty || doc.animations?.isEmpty == false else { return }
        let skeleton = try root.skin.map { key in
            guard let list = doc.skins,list.indices.contains(key) else { throw malformed }
            return list[key]
        }
        guard deltas.count <= 64,part.sources.count == part.vertices.count/2,abs(base.m.determinant) > 1e-15 else { throw malformed }
        let (map,tree) = try layout(for:index,skin:skeleton)
        guard let local = map[index] else { throw malformed }
        var rig = ModelMotion(nodes:tree,node:local,rest:base.m)
        rig.group = group
        rig.actions = try animation(index,map,morphs:deltas.count)
        guard skeleton != nil || !deltas.isEmpty || rig.actions.contains(where:{ !$0.channels.isEmpty }) else { return }
        if let skeleton { try skin(skeleton,primitive,indices:part.sources,count:count,map:map,rig:&rig) }
        let radius = part.radius
        rig.reference = SIMD4(part.center,radius)
        if !deltas.isEmpty {
            try reserveMotion(part.sources.count*32*deltas.count)
            let names = mesh.extras?.targetNames ?? []
            rig.defaults = root.weights ?? mesh.weights ?? Array(repeating:0,count:deltas.count)
            guard rig.defaults.count == deltas.count else { throw malformed }
            var values = [SIMD4<Float>]()
            values.reserveCapacity(part.vertices.count*deltas.count)
            for (n,delta) in deltas.enumerated() {
                rig.names.append(names.indices.contains(n) ? names[n] : "変形 \(n+1)")
                let positions = try delta["POSITION"].map { try stream($0,dim:3) }
                let normals = try delta["NORMAL"].map { try stream($0,dim:3) }
                guard (positions?.count ?? count) == count,(normals?.count ?? count) == count else { throw malformed }
                for i in part.sources {
                    var shift = base.m * SIMD4(positions?.vector(i) ?? .zero,0)
                    shift /= radius;shift.w = 0
                    let normal = base.normal*(normals?.vector(i) ?? .zero)
                    guard (0..<3).allSatisfy({abs(shift[$0]) <= 1e8 && abs(normal[$0]) <= 1e8}) else { throw malformed }
                    values.append(shift);values.append(SIMD4(normal,0))
                }
            }
            rig.morphs = values.withUnsafeBytes { Data($0) }
        }
        try rig.validate(vertices:part.sources.count)
        part.motion = rig
    }
}

