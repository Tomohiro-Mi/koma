import Foundation
import simd

/// Reusable observations for matchmoving. Time is always local to the
/// selected range. CSV interchanges zero-based frames and top-left pixel centers.
public struct FeatureTracks:Sendable,Equatable,Codable {
    public struct Dot:Identifiable,Hashable,Sendable,Codable {
        public var id:Int
        public var x,y:Double
        public init(_ id:Int,_ x:Double,_ y:Double) { self.id = id;self.x = x;self.y = y }
        public var position:SIMD2<Double> { SIMD2(x,y) }
    }
    public var frames:[[Dot]]
    public let width,height:Int,fps:FrameRate
    public var size:CGSize { CGSize(width:width,height:height) }
    public init(_ frames:[[Dot]],width:Int,height:Int,fps:FrameRate) {
        self.frames = frames;self.width = width;self.height = height;self.fps = fps
    }
    public var count:Int { frames.reduce(0) { $0+$1.count } }
    public var identities:[Int] { Set(frames.lazy.flatMap { $0.map(\.id) }).sorted() }
    public func validate() throws {
        guard (16...16384).contains(width),(16...16384).contains(height),(1...1000).contains(fps),
              (2...12000).contains(frames.count),count <= 1_500_000 else {
            throw StudioError("カメラ追跡は 2〜12,000 フレーム、観測点の合計 150 万点以内で指定してください。")
        }
        for (i,row) in frames.enumerated() {
            guard row.count <= 1000,Set(row.map(\.id)).count == row.count,
                  row.allSatisfy({ $0.id >= 0 && $0.id < Int(Int32.max) && abs($0.x) <= Double(width)*3 && abs($0.y) <= Double(height)*3 }) else {
                throw StudioError("\(i) フレーム目に重複する番号、無効な座標、または 1,000 個を超える点があります。")
            }
        }
    }
    public func csv() -> Data {
        var text = "frame,id,x,y\n"
        for (i,row) in frames.enumerated() { for d in row { text += "\(i),\(d.id),\(d.x),\(d.y)\n" } }
        return Data(text.utf8)
    }
    public static func parse(_ data:Data,width:Int,height:Int,fps:FrameRate,length:Int) throws -> Self {
        guard (2...12000).contains(length),data.count <= 96*1024*1024,let body = String(data:data,encoding:.utf8) else {
            throw StudioError("点の一覧は 96 MB 以下の UTF-8 の CSV で読み込めます。")
        }
        let rows = body.split(whereSeparator:\.isNewline)
        guard rows.first?.trimmingCharacters(in:CharacterSet(charactersIn:"\u{feff} \t")) == "frame,id,x,y" else {
            throw StudioError("CSV の見出しは frame,id,x,y にしてください。")
        }
        var values = [[Dot]](repeating:[],count:length)
        for (i,row) in rows.dropFirst().enumerated() {
            let f = row.split(separator:",",omittingEmptySubsequences:false).map { $0.trimmingCharacters(in:.whitespaces) }
            guard f.count == 4,let time = Int(f[0]),let id = Int(f[1]),let x = Double(f[2]),let y = Double(f[3]),
                  values.indices.contains(time),values[time].count < 1000 else {
                throw StudioError("点の一覧の \(i+2) 行目を確認してください。先頭は 0 フレームです。")
            }
            values[time].append(Dot(id,x,y))
        }
        let out = Self(values,width:width,height:height,fps:fps)
        try out.validate();return out
    }
}


/// Sparse geometry in the same right-handed coordinates as the stage.
/// Per-frame errors are measured in original project pixels.
public struct CameraSurvey:Codable,Equatable,Sendable {
    public struct Marker:Identifiable,Hashable,Codable,Sendable {
        public var id:Int
        public var point:SIMD3<Double>
        public var first,last,samples:Int
        public var rms:Double
        public init(id:Int,point:SIMD3<Double>,first:Int,last:Int,samples:Int,rms:Double) {
            self.id = id;self.point = point;self.first = first;self.last = last;self.samples = samples;self.rms = rms
        }
    }
    public var points:[Marker]
    public var errors:[Double?]
    public var pivot:Bool
    public var width,height:Int,fps:FrameRate
    public var observations:Int
    public var rejected:Int
    public var rms:Double
    public init(_ q:FeatureTracks,points:[Marker],errors:[Double?],pivot:Bool,count:Int,rms:Double) {
        width = q.width;height = q.height;fps = q.fps
        self.points = points;self.errors = errors;self.pivot = pivot
        self.rms = rms;observations = count;rejected = q.count-count
    }
    public func validate() throws {
        guard width > 0,height > 0,(1...1000).contains(fps),points.count <= 150000,
              (2...12000).contains(errors.count),Set(points.map(\.id)).count == points.count,
              (0...1e6).contains(rms),errors.allSatisfy({ (0...1e6).contains($0 ?? 0) }),
              points.allSatisfy({ v in
                  v.first>=0 && v.last < errors.count && v.first<=v.last && v.samples >= 1 && (0...1e6).contains(v.rms) &&
                  simd_length(v.point)<1e7
              }) else { throw StudioError("3D カメラの追跡結果を確認してください。") }
    }
    public func ply() -> Data {
        var out = "ply\nformat ascii 1.0\nelement vertex \(points.count)\nproperty double x\nproperty double y\nproperty double z\nproperty int id\nproperty double rms\nend_header\n"
        for pt in points {
            out += "\(pt.point.x) \(pt.point.y) \(pt.point.z) \(pt.id) \(pt.rms)\n"
        }
        return Data(out.utf8)
    }
}

