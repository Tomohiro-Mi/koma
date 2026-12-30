import Foundation
import KomaCore
import simd

extension ModelMotion {
    public func animatedWeights(at time:Double) -> [Float] {
        if let authored = authoredWeights(at:time) { return authored }
        guard let take = active,let channel = take.channels.first(where:{ $0.node == node && $0.property == .weights }) else { return defaults }
        return channel.value(at:Float(playback.position(time,duration:take.duration)))
    }

    struct Sample {
        let world:[simd_float4x4]
        let weights:[Float]
        let palette:[SIMD4<Float>]
        let joints:Int
    }

    /// Geometry is stored in the normalized, imported rest pose. Bring it back
    /// into glTF coordinates, animate there, then return to the same Koma space.
    func sampled(at time:Double) -> Sample? {
        guard nodes.indices.contains(node),reference.w > 0 else { return nil }
        var current = nodes, weights = defaults
        if let take = active {
            let t = Float(playback.position(time,duration:take.duration))
            for channel in take.channels {
                let n = channel.node
                guard current.indices.contains(n) else { return nil }
                let v = channel.value(at:t)
                switch channel.property {
                case .translation: current[n].position = SIMD3(v[0],v[1],v[2])
                case .scale: current[n].scale = SIMD3(v[0],v[1],v[2])
                case .rotation: current[n].rotation = SIMD4(v[0],v[1],v[2],v[3])
                case .weights: if n == node { weights = v }
                }
            }
        }
        if let values = authoredWeights(at:time) { weights = values }
        var world = [simd_float4x4]()
        world.reserveCapacity(current.count)
        for n in current {
            if let parent = n.parent {
                guard world.indices.contains(parent) else { return nil }
                world.append(world[parent]*n.transform())
            } else { world.append(n.transform()) }
        }
        let q = reference
        var space = simd_float4x4(diagonal:SIMD4(q.w,q.w,q.w,1))
        space.columns.3 = SIMD4(q.x,q.y,q.z,1)
        let src = restInverse.value*space, dst = space.inverse
        var packed = [SIMD4<Float>]()
        packed.reserveCapacity(max(1,joints.count)*8+weights.count)
        func store(_ m:simd_float4x4) -> Bool {
            let h = dst*m*src
            guard Matrix(h).valid else { return false }
            let normal = abs(h.determinant) > 1e-12 ? h.inverse.transpose : matrix_identity_float4x4
            guard Matrix(normal).valid else { return false }
            packed += [h.columns.0,h.columns.1,h.columns.2,h.columns.3,
                       normal.columns.0,normal.columns.1,normal.columns.2,normal.columns.3]
            return true
        }
        if joints.isEmpty {
            guard store(world[node]) else { return nil }
        } else {
            for joint in joints {
                guard world.indices.contains(joint.node),store(world[joint.node]*joint.inverseBind.value) else { return nil }
            }
        }
        for w in weights { packed.append(SIMD4(w,0,0,0)) }
        return Sample(world:world,weights:weights,palette:packed,joints:max(1,joints.count))
    }
}

