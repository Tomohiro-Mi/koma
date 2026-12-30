import Foundation

/// 撮影素材の色空間を ACES にそろえて色を整え、出力先（SDR・P3・HDR）ごとに変換する設定。
/// 変換は 3D の表として作品に内蔵するので、ほかの Mac でも同じ色になる。
public struct ColorFlow:Codable,Equatable,Sendable {
    public enum Version:String,Codable,CaseIterable,Sendable {
        case aces13 = "1.3",aces20 = "2.0"
        public var label:String { "ACES "+rawValue }
    }
    public enum Output:String,Codable,CaseIterable,Sendable {
        case sdr,p3,hdr
        public var label:String { switch self { case .sdr:"SDR · Rec.709";case .p3:"P3 D65";case .hdr:"HDR · 1000 nit" } }
    }
    public var enabled = true
    public var version = Version.aces20
    /// 色空間の名前 → ACEScct への表
    public var inputs = [String:ColorTable]()
    /// ACEScct → 各出力の表
    public var outputs = [String:ColorTable]()
    /// 素材 → 撮影時の色空間。書かれていない素材は、これまでどおり表示用の色として扱う。
    public var sources = [UUID:String]()
    public init() {}

    public func input(_ media:UUID?) -> ColorTable? {
        guard enabled,let media,let name = sources[media] else { return nil }
        return inputs[name]
    }
    public func output(_ o:Output) -> ColorTable? { outputs[o.rawValue] }
    public func validate() throws {
        guard inputs.count <= 32,outputs.count <= 8,sources.count <= 100_000 else { throw StudioError("色の設定が多すぎます。") }
        for t in Array(inputs.values)+Array(outputs.values) { try t.validate() }
        if enabled,!sources.isEmpty { guard Output.allCases.allSatisfy({ outputs[$0.rawValue] != nil }) else { throw StudioError("出力用の色の表が不足しています。") } }
    }
}
