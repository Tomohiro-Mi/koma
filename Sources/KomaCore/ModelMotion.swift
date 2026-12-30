import Foundation
import simd

/// Embedded glTF motion. All node references are indices into a parent-first
/// table. Skin indices and morph deltas use the same expanded vertex order as
/// ObjectMesh, so Metal can apply them before both the colour and shadow passes.
public struct ModelMotion: Codable, Equatable, Sendable {
    public struct Matrix: Codable, Equatable, Sendable {
        public var x,y,z,w: SIMD4<Float>
        public init(_ m:simd_float4x4) { (x,y,z,w) = m.columns }
        public var value:simd_float4x4 { simd_float4x4(columns:(x,y,z,w)) }
        public var valid:Bool { [x,y,z,w].allSatisfy { v in (0..<4).allSatisfy { abs(v[$0]) <= 1e12 } } }
    }
    public struct Node: Codable, Equatable, Sendable {
        public var name:String
        public var parent:Int?
        public var position = SIMD3<Float>.zero
        public var rotation = SIMD4<Float>(0,0,0,1)
        public var scale = SIMD3<Float>(repeating:1)
        public var matrix:Matrix?
        public init(_ name:String,parent:Int? = nil) { self.name = name; self.parent = parent }
        public func transform() -> simd_float4x4 {
            if let matrix { return matrix.value }
            let q = simd_quatf(vector:rotation)
            var m = q.length > 1e-8 ? simd_float4x4(q.normalized) : matrix_identity_float4x4
            m.columns.0 *= scale.x; m.columns.1 *= scale.y; m.columns.2 *= scale.z
            m.columns.3 = SIMD4(position,1)
            return m
        }
    }
    public struct Joint: Codable, Equatable, Sendable {
        public var node:Int
        public var inverseBind:Matrix
        public init(node:Int,inverseBind:simd_float4x4) { self.node = node;self.inverseBind = Matrix(inverseBind) }
    }
    public enum Property:String,Codable,Sendable { case translation,rotation,scale,weights }
    public enum Mode:String,Codable,Sendable { case step = "STEP",linear = "LINEAR",cubic = "CUBICSPLINE" }
    public struct Channel: Codable, Equatable, Sendable {
        public var node:Int
        public var property:Property
        public var interpolation:Mode
        public var times:[Float]
        public var dimensions:Int
        public var values:[Float]
        public init(_ node:Int,_ property:Property,_ mode:Mode,times:[Float],dimensions:Int,values:[Float]) {
            self.node = node;self.property = property;self.interpolation = mode
            self.times = times; self.dimensions = dimensions; self.values = values
        }
        public func value(at t:Float) -> [Float] {
            let stride = interpolation == .cubic ? dimensions*3 : dimensions
            func key(_ k:Int) -> [Float] {
                let a = k*stride + (interpolation == .cubic ? dimensions : 0)
                return Array(values[a..<(a+dimensions)])
            }
            guard let first = times.first,let last = times.last else { return [] }
            if t <= first { return key(0) }
            if t >= last { return key(times.count-1) }
            var a = 0,b = times.count-1
            while b > a+1 {
                let mid = (a+b)/2
                if times[mid] <= t { a = mid } else { b = mid }
            }
            let start = key(a)
            if interpolation == .step { return start }
            let end = key(b)
            let dt = max(Float(1e-8),times[b]-times[a])
            let s = (t-times[a])/dt
            var out = start
            if interpolation == .cubic {
                let ss = s*s, cube = ss*s
                let u = 2*cube-3*ss+1, v = (cube-2*ss+s)*dt, w = (cube-ss)*dt
                for i in 0..<dimensions {
                    let sum = start[i]*u + end[i]*(1-u)
                    out[i] = sum + values[a*stride+dimensions*2+i]*v + values[b*stride+i]*w
                }
            } else if property == .rotation {
                let q = simd_quatf(vector:SIMD4(start[0],start[1],start[2],start[3]))
                let r = simd_quatf(vector:SIMD4(end[0],end[1],end[2],end[3]))
                if q.length > 0.00001 && r.length > 0.00001 {
                    let result = simd_slerp(q.normalized,r.normalized,s).vector
                    return [result.x,result.y,result.z,result.w]
                }
            } else {
                for i in 0..<dimensions { out[i] = start[i]+(end[i]-start[i])*s }
            }
            return out
        }
    }
    public struct Take: Codable, Equatable, Sendable {
        public var name:String
        public var duration:Double
        public var channels:[Channel]
        public init(_ name:String,duration:Double,channels:[Channel]) { self.name = name; self.duration = duration; self.channels = channels }
    }
    public enum Loop:String, Codable, Sendable, CaseIterable, Identifiable {
        case once = "終端で停止", cycle = "繰り返す", bounce = "往復"
        public var id:String { rawValue }
    }
    public struct Playback: Codable, Equatable, Sendable {
        public var selected = 0
        public var rate = 1.0
        public var offset = 0.0
        public var loop:Loop = .cycle
        public var reverse = false
        public init() {}
        public func position(_ t:Double,duration:Double) -> Double {
            guard duration > 0 else { return 0 }
            let at = t*rate+offset
            let u:Double
            switch loop {
            case .once: u = at.clamped(to:0...duration)
            case .cycle: u = at-floor(at/duration)*duration
            case .bounce:
                let x = at-floor(at/(duration*2))*(duration*2)
                u = duration-abs(x-duration)
            }
            return reverse ? duration-u : u
        }
    }

    public var group = UUID()
    public var nodes:[Node]
    public var node:Int
    public var restInverse:Matrix
    public var joints:[Joint] = []
    public var actions:[Take] = []
    public var vertexGroups = 0
    public var influences:Data?
    public var morphs:Data?
    public var names:[String] = []
    public var defaults:[Float] = []
    public var overrideWeights:[Float]?
    public struct ShapeKey: Codable, Equatable, Sendable {
        public var seconds:Double
        public var weights:[Float]
    }
    public var morphKeys:[ShapeKey]?
    public func authoredWeights(at seconds:Double) -> [Float]? {
        guard let keys = morphKeys, let first = keys.first, let last = keys.last else { return overrideWeights }
        if seconds <= first.seconds { return first.weights }
        if seconds >= last.seconds { return last.weights }
        var a = 0, b = keys.count-1
        while a+1 < b {
            let mid = (a+b)/2
            if keys[mid].seconds <= seconds { a = mid } else { b = mid }
        }
        let t = Float((seconds-keys[a].seconds)/(keys[b].seconds-keys[a].seconds))
        return zip(keys[a].weights,keys[b].weights).map { $0+($1-$0)*t }
    }
    public mutating func setMorph(_ values:[Float],at seconds:Double,keyframe:Bool) {
        guard values.count == defaults.count,values.allSatisfy({ abs($0) <= 10000 }),abs(seconds) <= 1e9 else { return }
        if keyframe || morphKeys?.isEmpty == false {
            var keys = morphKeys ?? []
            keys.removeAll { abs($0.seconds-seconds) < 1e-5 }
            keys.append(ShapeKey(seconds:seconds,weights:values))
            morphKeys = keys.sorted { $0.seconds < $1.seconds }
            overrideWeights = nil
        } else { overrideWeights = values }
    }
    public mutating func removeMorph(at seconds:Double) {
        guard var keys = morphKeys else { return }
        keys.removeAll { abs($0.seconds-seconds) < 1e-5 }
        morphKeys = keys.isEmpty ? nil : keys
    }
    /// The original part's rest center and radius in unnormalized glTF space.
    public var reference = SIMD4<Float>(0,0,0,1)
    public var playback = Playback()
    public init(nodes:[Node],node:Int,rest:simd_float4x4) {
        self.nodes = nodes;self.node = node;self.restInverse = Matrix(rest.inverse)
    }
    public var active:Take? { actions.indices.contains(playback.selected) ? actions[playback.selected] : nil }
    public func validate(vertices:Int) throws {
        let invalid = StudioError("3D モデルの動作、関節、変形のデータを確認してください。")
        guard vertices > 0, vertices <= ObjectMesh.maxTriangles*3, nodes.indices.contains(node), nodes.count <= 8192,
              restInverse.valid, (0..<4).allSatisfy({ abs(reference[$0]) <= 1e12 }), reference.w > 0,
              joints.count <= 512, actions.count <= 256,
              joints.allSatisfy({ nodes.indices.contains($0.node) && $0.inverseBind.valid }),
              (0...2).contains(vertexGroups), (vertexGroups > 0) == !joints.isEmpty,
              (influences?.count ?? 0) == vertices*vertexGroups*16,
              defaults.count <= 64,defaults.count == names.count,(morphs?.count ?? 0) == vertices*defaults.count*32,
              (overrideWeights?.count ?? defaults.count) == defaults.count,
              (defaults+(overrideWeights ?? [])).allSatisfy({ abs($0) <= 10000 }),
              (0...100).contains(playback.rate),abs(playback.offset) <= 1e9 else { throw invalid }
        if let keys = morphKeys {
            guard keys.count <= 100_000,zip(keys,keys.dropFirst()).allSatisfy({$0.seconds < $1.seconds}),
                  keys.allSatisfy({ k in abs(k.seconds) <= 1e9 && k.weights.count == defaults.count && k.weights.allSatisfy({abs($0) <= 10000}) }) else { throw invalid }
        }
        for i in nodes.indices {
            let n = nodes[i]
            guard n.parent.map({ $0 >= 0 && $0 < i }) != false,n.name.utf8.count < 4096,Matrix(n.transform()).valid else { throw invalid }
        }
        var budget = 0
        for take in actions {
            guard (0...1e8).contains(take.duration),take.channels.count <= 32768 else { throw invalid }
            var targets = Set<String>()
            for c in take.channels {
                guard nodes.indices.contains(c.node),c.dimensions > 0,c.dimensions <= 64,!c.times.isEmpty,
                      targets.insert("\(c.node)"+c.property.rawValue).inserted,
                      c.dimensions == (c.property == .weights ? defaults.count : c.property == .rotation ? 4 : 3),
                      c.values.count == c.times.count*c.dimensions*(c.interpolation == .cubic ? 3:1),
                      c.times.first! >= 0,c.times.last! <= 1e8,zip(c.times,c.times.dropFirst()).allSatisfy({$0 < $1}),
                      c.values.allSatisfy({abs($0) <= 1e12}) else { throw invalid }
                budget += c.values.count+c.times.count
                if budget > 6_000_000 { throw invalid }
            }
        }
        if let packed = influences {
            let ok = packed.withUnsafeBytes { buf -> Bool in
                for i in stride(from:0,to:packed.count,by:16) {
                    for k in 0..<4 where Int(buf.loadUnaligned(fromByteOffset:i+2*k,as:UInt16.self)) >= joints.count { return false }
                }
                return true
            }
            if !ok { throw invalid }
        }
    }
}

