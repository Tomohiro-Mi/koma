import Foundation
import simd
import KomaCore

extension GLTFScene {
    struct Camera:Decodable {
        struct Perspective:Decodable { let yfov:Double,znear:Double,zfar:Double?,aspectRatio:Double? }
        struct Ortho:Decodable { let xmag,ymag,znear,zfar:Double }
        let name:String?,type:String,perspective:Perspective?,orthographic:Ortho?
    }
    struct LightNode:Decodable {
        struct Link:Decodable { let light:Int }
        let KHR_lights_punctual:Link?
    }
    struct DocumentExtensions:Decodable {
        struct Lamps:Decodable { let lights:[Light] }
        let KHR_lights_punctual:Lamps?
    }
    struct Light:Decodable {
        struct Spot:Decodable { let innerConeAngle:Double?,outerConeAngle:Double? }
        let name:String?,type:String,color:[Double]?,intensity:Double?,range:Double?,spot:Spot?
    }
}
extension GLTFScene.Loader {
    mutating func addFixtures(index:Int,node:GLTFScene.Node) throws {
        let invalid = StudioError("glTF に含まれるカメラ・光源の参照先、種類、画角、強さを確認してください。")
        let (map,tree) = try layout(for:index,skin:nil)
        guard let slot = map[index] else { throw invalid }
        var motion = ModelMotion(nodes:tree,node:slot,rest:matrix_identity_float4x4)
        motion.group = group
        motion.actions = try animation(index,map,morphs:0)
        if motion.actions.allSatisfy({ $0.channels.isEmpty }) { motion.actions = [] }
        try motion.validate(vertices:1)
        if let ref = node.camera {
            guard let list = doc.cameras,list.indices.contains(ref) else { throw invalid }
            let c = list[ref]
            let name = node.name ?? c.name ?? "カメラ \(ref+1)"
            var f:StageFixture
            if c.type == "perspective",let view = c.perspective {
                guard view.yfov > 0,view.yfov < .pi,view.znear > 0,view.zfar.map({$0 > view.znear}) != false else { throw invalid }
                f = StageFixture(.perspective,name:name); f.pose = StageFixture.Pose()
                f.pose.angle = view.yfov*180/Double.pi
            } else if c.type == "orthographic",let view = c.orthographic {
                guard view.ymag > 0,view.xmag > 0,view.znear >= 0,view.zfar > view.znear else { throw invalid }
                f = StageFixture(.orthographic,name:name); f.pose = StageFixture.Pose()
                f.pose.halfHeight = view.ymag
            } else { throw invalid }
            f.imported = motion
            fixtures.append(f)
        }
        if let ref = node.extensions?.KHR_lights_punctual?.light {
            guard let list = doc.extensions?.KHR_lights_punctual?.lights,list.indices.contains(ref) else { throw invalid }
            let l = list[ref]
            let kind:StageFixture.Kind
            switch l.type {
            case "point":kind = .point
            case "spot":kind = .spot
            case "directional":kind = .directional
            default:throw invalid
            }
            let color = l.color ?? [1,1,1]
            guard color.count == 3,color.allSatisfy({ (0...1).contains($0) }),
                  (l.intensity ?? 1) >= 0,l.range.map({ $0 > 0 }) != false else { throw invalid }
            var f = StageFixture(kind,name:node.name ?? l.name ?? "照明 \(ref+1)")
            f.pose = StageFixture.Pose()
            f.pose.color = RGBA(color[0],color[1],color[2])
            f.pose.range = l.range ?? 0;f.pose.intensity = l.intensity ?? 1
            if kind == .spot {
                let outer = l.spot?.outerConeAngle ?? Double.pi/4,inner = l.spot?.innerConeAngle ?? 0
                guard inner >= 0,inner < outer,outer <= Double.pi/2+0.000001 else { throw invalid }
                f.pose.angle = min(179.9999,outer*360/Double.pi)
                f.pose.falloff = 1-inner/outer
            }
            f.imported = motion
            fixtures.append(f)
        }
        guard fixtures.count <= 56 else { throw invalid }
    }
}
