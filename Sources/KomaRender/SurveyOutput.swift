import Foundation
import KomaCore
import simd

public enum SurveyOutput {
    public enum Surface:String,CaseIterable,Sendable { case floor = "床",wall = "壁" }
    public struct Alignment:Hashable,Sendable {
        public var marks:[Int] = []
        public var surface = Surface.floor
        public var distance = 1.0
        public var scaled = false
        public init() {}
    }
    typealias V = SIMD3<Double>
    typealias M = simd_double3x3
    public static func align(_ camera:StageFixture,_ selection:Alignment) throws -> StageFixture {
        guard var data = camera.survey else { throw StudioError("このカメラに点群はありません。") }
        let ids = selection.marks
        if ids.isEmpty { return camera }
        let picked = ids.compactMap { id in data.points.first(where:{ $0.id == id })?.point }
        guard picked.count == ids.count,picked.count<=3 else { throw StudioError("原点、横方向、面の順に 3 点まで選べます。") }
        let origin = picked[0],eye = V(camera.pose.position)
        var rot = matrix_identity_double3x3,scale = 1.0
        if picked.count>=2 {
            let dx = picked[1]-origin,len = simd_length(dx)
            guard len>0.00001,(0.001...10000).contains(selection.distance) else { throw StudioError("離れた 2 点と正の長さを指定してください。") }
            let x = dx/len
            if selection.scaled {
                guard !data.pivot else { throw StudioError("三脚の映像の奥行きと実寸は決められません。") }
                scale = selection.distance/len
            }
            let third = picked.count == 3 ? picked[2]-origin:V(0,1,0)
            var normal = simd_cross(x,simd_normalize(third))
            guard simd_length(normal)>0.035 else { throw StudioError("一直線上にならないよう、もう 1 点を選び直してください。") }
            normal = simd_normalize(normal)
            if simd_dot(normal,eye-origin)<0 { normal = -normal }
            if selection.surface == .floor && picked.count == 3 {
                rot = M(rows:[x,normal,simd_cross(x,normal)])
            } else { rot = M(rows:[x,simd_cross(normal,x),normal]) }
        }
        func position(_ v:V)->V { rot*(v-origin)*scale }
        func oriented(_ p:StageFixture.Pose)->StageFixture.Pose {
            var v = p
            let q = simd_quatf(vector:SIMD4<Float>(simd_quatd(rot).vector))*p.orientation
            v.set(SIMD3<Float>(position(V(p.position))),rotation:q.normalized)
            v.focus = max(0.001,simd_length(position(V(p.position))))
            return v
        }
        for i in data.points.indices { data.points[i].point = position(data.points[i].point) }
        var next = camera;next.survey = data
        next.pose = oriented(camera.pose);next.keys = []
        for key in camera.keys {
            var p = oriented(key)
            if let prev = next.keys.last { p.unwrap(after:prev) }
            next.keys.append(p)
        }
        try data.validate();return next
    }


    public struct Target:Identifiable,Sendable {
        public var id:Int
        public var x,y,rms:Double
    }
    public static func targets(_ camera:StageFixture,frame:Int,includingHidden:Bool = false) -> [Target] {
        guard let survey = camera.survey else { return [] }
        let pose = camera.sample(at:Double(frame)/Double(survey.fps)),r = pose.orientation.inverse
        let w = Double(survey.width),h = Double(survey.height),f = h/(2*tan(pose.angle*Double.pi/360))
        var visible = [Target]()
        for m in survey.points where includingHidden || (m.first <= frame && m.last >= frame) {
            let u = V(r.act(SIMD3<Float>(m.point)-pose.position))
            if u.z >= -0.005 { continue }
            let x = 0.5-f*u.x/(w*u.z),y = 0.5+f*u.y/(h*u.z)
            if x >= 0 && x <= 1 && y >= 0 && y <= 1 {
                visible.append(Target(id:m.id,x:x,y:y,rms:m.rms))
            }
        }
        return visible
    }
    public static func apply(_ camera:StageFixture,to scene:Scene3D,shift:Double = 0,replace:UUID? = nil) throws -> Scene3D {
        var s = scene,varCam = camera
        var rig = s.stage.rig
        for i in varCam.keys.indices { varCam.keys[i].seconds += shift }
        varCam.pose.seconds += shift
        if let replace,let i = rig.items.firstIndex(where:{ $0.id == replace }) {
            varCam.id = replace;rig.items[i] = varCam
        } else {
            varCam.id = UUID();rig.items.append(varCam)
        }
        rig.camera = varCam.id;s.stage.rig = rig
        try s.validate();return s
    }

    /// Self-contained glTF camera animation. Repeat the final sample at
    /// range.end so even looping players can show the last frame.
    public static func gltf(_ camera:StageFixture,sourceStart:Double = 0,models:[Model3D] = []) throws -> Data {
        guard let data = camera.survey,camera.kind == .perspective else { throw StudioError("追跡した透視カメラを選んでください。") }
        try data.validate()
        let n = data.errors.count
        let ratio = Double(data.width)/Double(data.height)
        var times = [Float](),translations = [Float](),rotations = [Float]()
        var prev:SIMD4<Float>?
        let angle = camera.worldPose(at:sourceStart,models:models).angle
        for i in 0...n {
            let t = Double(min(i,n-1))/Double(data.fps)
            let p = camera.worldPose(at:sourceStart+t,models:models)
            guard abs(p.angle-angle)<0.0001 else { throw StudioError("glTF のカメラには固定画角を指定してください。") }
            let v = p.position
            var q = p.orientation.normalized.vector
            if let prev,simd_dot(prev,q)<0 { q = -q }
            prev = q
            times.append(Float(Double(i)/Double(data.fps)))
            translations.append(contentsOf:[v.x,v.y,v.z]);rotations.append(contentsOf:[q.x,q.y,q.z,q.w])
        }
        var bytes = Data(),views = [[String:Any]]()
        for series in [times,translations,rotations] {
            views.append(["buffer":0,"byteOffset":bytes.count,"byteLength":series.count*4])
            for v in series {
                var bits = v.bitPattern.littleEndian
                withUnsafeBytes(of:&bits) { bytes.append(contentsOf:$0) }
            }
        }
        let accessors:[[String:Any]] = [
            ["bufferView":0,"componentType":5126,"count":n+1,"type":"SCALAR","min":[0],"max":[times.last!]],
            ["bufferView":1,"componentType":5126,"count":n+1,"type":"VEC3"],
            ["bufferView":2,"componentType":5126,"count":n+1,"type":"VEC4"]
        ]
        let projection:[String:Any] = ["aspectRatio":ratio,"yfov":angle*Double.pi/180,"znear":0.01]
        let animation:[String:Any] = [
            "name":"Camera",
            "samplers":[["input":0,"output":1,"interpolation":"LINEAR"],["input":0,"output":2,"interpolation":"LINEAR"]],
            "channels":[["sampler":0,"target":["node":0,"path":"translation"]],["sampler":1,"target":["node":0,"path":"rotation"]]]
        ]
        let doc:[String:Any] = [
            "asset":["version":"2.0","generator":"Koma"],"scene":0,"scenes":[["nodes":[0]]],
            "nodes":[["name":camera.name,"camera":0,"translation":Array(translations.prefix(3)),"rotation":Array(rotations.prefix(4))]],
            "cameras":[["name":camera.name,"type":"perspective","perspective":projection]],
            "animations":[animation],"accessors":accessors,"bufferViews":views,
            "buffers":[["byteLength":bytes.count,"uri":"data:application/octet-stream;base64,"+bytes.base64EncodedString()]]
        ]
        return try JSONSerialization.data(withJSONObject:doc,options:[.sortedKeys,.withoutEscapingSlashes])
    }
}


public extension SurveyOutput {
    /// If an existing 3D scene is targeted, preserve its other camera cuts.
    /// Otherwise create a transparent overlay on a new lane above the source.
    @discardableResult static func place(_ camera:StageFixture,in p:inout Project,clip:UUID,start:Int,
                                         model:Model3D,replace:UUID? = nil) throws -> UUID {
        guard let c = p.clip(clip),let index = p.locate(clip),let data = camera.survey,data.fps == p.fps,
              data.width == p.settings.width,data.height == p.settings.height else {
            throw StudioError("対象または映像サイズが変わりました。もう一度解析してください。")
        }
        let end = start+data.errors.count
        let span = (start..<end).clamped(to:c.range)
        guard !span.isEmpty else { throw StudioError("カメラの時刻が対象の外です。") }
        if let scene = c.scene {
            guard !p.tracks[index.track].isLocked else { throw StudioError("トラックがロックされています。") }
            let t = c.designTime(Double(start-c.start),fps:p.fps)
            let until = t+p.seconds(data.errors.count)
            var result = try apply(camera,to:scene,shift:t,replace:replace)
            let shouldCut = !scene.stage.rig.cuts.isEmpty || start>c.start || end<c.end
            if shouldCut,let key = result.stage.rig.camera {
                result.stage.rig.camera = scene.stage.rig.camera
                result.stage.rig.cut(at:t,to:key)
                if end<c.end {
                    result.stage.rig.cut(at:until,to:scene.stage.rig.selected(at:until))
                }
            }
            try result.validate()
            p.update(c.id) { $0.scene = result }
            return c.id
        }
        var scene = try apply(camera,to:Scene3D(model))
        scene.stage.floorY = 0
        var next = Clip(content:.scene(scene),start:span.lowerBound,duration:span.count,name:"3D 追跡・"+model.label)
        if span.lowerBound>start { next.designOffset = p.seconds(span.lowerBound-start) }
        let lane = p.addTrack(.video,name:"カメラ合成")
        p.tracks[lane].clips = [next]
        return next.id
    }
    /// Remove the clip's design offset from a solved and subsequently
    /// trimmed camera so it can be anchored again without shifting the shot.
    static func localized(_ c:Clip,fps:FrameRate) -> (camera:StageFixture,start:Int)? {
        guard let scene = c.scene else { return nil }
        let items = scene.stage.rig.items
        guard var shot = items.first(where:{ $0.id == scene.stage.rig.camera && $0.survey != nil }) ?? items.last(where:{ $0.survey != nil }),
              let s = shot.survey,s.fps == fps,let first = shot.keys.first,
              let firstGood = s.errors.firstIndex(where:{ $0 != nil }) else { return nil }
        let dt = first.seconds-Double(firstGood)/Double(fps)
        let start = c.start+Int(((dt-(c.designOffset ?? 0))*Double(fps)).rounded())
        shot.pose.seconds -= dt
        for i in shot.keys.indices { shot.keys[i].seconds -= dt }
        return (shot,start)
    }
}

