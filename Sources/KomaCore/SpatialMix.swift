import Foundation

/// 立体音響の配置。動かしたい音だけをオブジェクトにし、残りは 7.1.2 の固定チャンネル（ベッド）に置く。
public struct SpatialPoint:Codable,Equatable,Sendable,Identifiable {
    /// 作品のコマ
    public var frame:Int
    /// 左 −1 … 右 +1
    public var x:Double
    /// 後ろ −1 … 前 +1
    public var y:Double
    /// 耳の高さ 0 … 天井 +1
    public var z:Double
    public var id:Int { frame }
    public init(frame:Int,x:Double = 0,y:Double = 1,z:Double = 0) { self.frame = frame;self.x = x;self.y = y;self.z = z }
    var isValid:Bool { frame >= 0 && frame < Int(Int32.max) && (-1...1).contains(x) && (-1...1).contains(y) && (0...1).contains(z) }
}
public struct SpatialObject:Codable,Equatable,Sendable,Identifiable {
    public var id = UUID()
    public var name:String
    /// 役割全体か、1 つのクリップのどちらか
    public var role:AudioRole?
    public var clip:UUID?
    /// 左右の開き。0 なら 1 点から鳴る。
    public var width = 0.3
    /// 音の大きさ（広がり）
    public var size = 0.0
    public var points = [SpatialPoint(frame:0)]
    public init(_ name:String,role:AudioRole? = nil,clip:UUID? = nil) { self.name = name;self.role = role;self.clip = clip }
    public var isValid:Bool {
        (role != nil) != (clip != nil) && (0...1).contains(width) && (0...1).contains(size) && !points.isEmpty && points.count <= 10_000
            && points.allSatisfy(\.isValid) && zip(points,points.dropFirst()).allSatisfy { $0.frame < $1.frame }
    }
    public func position(at frame:Double) -> SpatialPoint {
        guard let first = points.first,let last = points.last else { return .init(frame:0) }
        if frame <= Double(first.frame) { return first }
        if frame >= Double(last.frame) { return last }
        var lo = 0,hi = points.count-1
        while hi-lo > 1 { let m = (lo+hi)/2;if Double(points[m].frame) <= frame { lo = m } else { hi = m } }
        let a = points[lo],b = points[hi],k = (frame-Double(a.frame))/Double(b.frame-a.frame)
        return .init(frame:Int(frame),x:a.x+(b.x-a.x)*k,y:a.y+(b.y-a.y)*k,z:a.z+(b.z-a.z)*k)
    }
    public mutating func set(_ p:SpatialPoint) {
        points.removeAll { $0.frame == p.frame };points.append(p);points.sort { $0.frame < $1.frame }
    }
}
public struct SpatialMix:Codable,Equatable,Sendable {
    public var objects = [SpatialObject]()
    public init() {}
    public static let limit = 32
    public var isValid:Bool {
        objects.count <= Self.limit && objects.allSatisfy(\.isValid) && Set(objects.map(\.id)).count == objects.count
            && Set(objects.compactMap(\.role)).count == objects.compactMap(\.role).count && Set(objects.compactMap(\.clip)).count == objects.compactMap(\.clip).count
    }
}
