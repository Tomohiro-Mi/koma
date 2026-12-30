import Foundation

public struct SpeakerSend:Codable,Equatable,Sendable {
    /// 各成分は倍数。LFE は左右を加算して 120 Hz でカットする。
    public var front:Double = 1
    public var center:Double = 0
    public var lfe:Double = 0
    public var rear:Double = 0
    public var side:Double = 0
    /// 天井。立体音響のベッド（7.1.2）だけで使う。
    public var height:Double?
    public init() {}
    public var valid:Bool { [front,center,lfe,rear,side,height ?? 0].allSatisfy { (0...2).contains($0) } }
    public static func standard(_ role:AudioRole) -> SpeakerSend {
        var v = SpeakerSend()
        switch role {
        case .voice: v.center = 1; v.front = 0
        case .effect: v.front = 0.8; v.rear = 0.45; v.side = 0.3
        case .music: v.rear = 0.22; v.side = 0.16
        case .original: break
        }
        return v
    }
}

public enum WaveLayout:String,CaseIterable,Codable,Sendable {
    case stereo, five, seven, stems
    public var label:String {
        switch self { case .stereo:"ステレオ";case .five:"5.1";case .seven:"7.1";case .stems:"役割別" }
    }
    public func names(_ roles:[AudioRole]) -> [String] {
        let bed = ["L","R","C","LFE","Lb","Rb"]
        switch self {
        case .stereo: return ["L","R"]
        case .five: return bed
        case .seven: return bed+["Ls","Rs"]
        case .stems: return roles.flatMap { [$0.rawValue+".L",$0.rawValue+".R"] }
        }
    }
    public var mask:UInt32 {
        switch self { case .stereo:3;case .five:0x3F;case .seven:0x63F;case .stems:0 }
    }
}

public extension MixerSettings {
    func send(_ role:AudioRole) -> SpeakerSend { self[role].speakers ?? .standard(role) }
}

