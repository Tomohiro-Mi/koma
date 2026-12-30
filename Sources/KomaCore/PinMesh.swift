import Foundation
import simd

/// Pin and lattice animation use normalized top-left coordinates. A pin may
/// be fixed in place and still rotate, stretch or change the local draw order.
public struct PinMesh:Hashable,Sendable,Codable {
    public enum Mode:String,CaseIterable,Codable,Sendable { case elastic = "しなやか",rigid = "形を保つ",grid = "格子" }
    public struct Pin:Identifiable,Codable,Hashable,Sendable {
        public var id = UUID()
        public var label:String
        public var x,y:Double
        public var dx = ScalarCurve(0)
        public var dy = ScalarCurve(0)
        public var angle = ScalarCurve(0)
        public var scale = ScalarCurve(1)
        public var front = ScalarCurve(0)
        public var weight = 1.0
        public var locked = false
        public init(_ x:Double,_ y:Double,name:String = "") { self.x = x;self.y = y;self.label = name }
        public func position(_ time:Double) -> SIMD2<Double> {
            SIMD2(x+dx.sample(time),y+dy.sample(time))
        }
        public var times:[Double] { Array(Set([dx,dy,angle,scale,front].flatMap { $0.keys.map(\.time) })).sorted() }
        public mutating func move(_ u:Double,_ v:Double,at t:Double,record:Bool) {
            let a = (u-x).clamped(to:-4...4),b = (v-y).clamped(to:-4...4)
            if record || !dx.keys.isEmpty || !dy.keys.isEmpty {
                dx.set(t,a);dy.set(t,b)
            } else { dx.value = a;dy.value = b }
        }
        public mutating func record(_ t:Double) {
            for k:WritableKeyPath<Pin,ScalarCurve> in [\.dx,\.dy,\.angle,\.scale,\.front] {
                let v = self[keyPath:k].sample(t)
                self[keyPath:k].set(t,v)
            }
        }
        public mutating func clear(_ t:Double) {
            dx.remove(t);dy.remove(t);angle.remove(t);scale.remove(t);front.remove(t)
        }
        var valid:Bool {
            label.count<=150 && abs(x)<=5 && abs(y)<=5 && (0.001...500).contains(weight) &&
            dx.valid(-4...4) && dy.valid(-4...4) && angle.valid(-36000...36000) && scale.valid(0.01...16) && front.valid(-10...10)
        }
    }
    public var pins = [Pin]()
    public var mode = Mode.rigid
    public var enabled = true
    public var fixedEdges = true
    public var falloff = 1.0
    public var strength = ScalarCurve(1)
    public var density = 44
    public var columns = 4,rows = 4
    public init() {}
    public static func grid(columns:Int,rows:Int) -> Self {
        var q = Self();q.mode = .grid;q.fixedEdges = false
        q.columns = columns.clamped(to:1...16);q.rows = rows.clamped(to:1...16)
        for j in 0...q.rows { for i in 0...q.columns {
            q.pins.append(Pin(Double(i)/Double(q.columns),Double(j)/Double(q.rows),name:"\(i+1)・\(j+1)"))
        } }
        return q
    }
    public func validate() throws {
        let count = pins.reduce(0) { n,p in n+p.dx.keys.count+p.dy.keys.count+p.angle.keys.count+p.scale.keys.count+p.front.keys.count }
        guard (1...16).contains(columns),(1...16).contains(rows), (6...135).contains(density),count <= 420000,
              pins.count <= (mode == .grid ? 289:96),mode != .grid || pins.count == (columns+1)*(rows+1),
              Set(pins.map(\.id)).count == pins.count,pins.allSatisfy(\.valid),
              (0.12...4).contains(falloff),strength.valid(-1...2) else {
            throw StudioError("変形の範囲とピンを確認してください。自由なピンは 96 本、格子は縦横 16 区画までです。")
        }
    }
    public func archive() throws -> Data {
        try validate()
        return try JSONEncoder().encode(self)
    }
    public static func read(_ data:Data) throws -> Self {
        guard data.count<=48*1024*1024 else { throw StudioError("変形ファイルは 48 MB 以内で読み込めます。") }
        let mesh = try JSONDecoder().decode(Self.self,from:data)
        try mesh.validate();return mesh
    }
    public func timed(_ map:(Double)->Double) -> Self {
        var out = self;out.strength = strength.timed(map)
        for i in pins.indices {
            for k:WritableKeyPath<Pin,ScalarCurve> in [\.dx,\.dy,\.angle,\.scale,\.front] {
                out.pins[i][keyPath:k] = pins[i][keyPath:k].timed(map)
            }
        }
        return out
    }
}

