import CoreImage
import Foundation
import KomaCore

/// 撮影素材 → ACEScct → 出力先。表は作品に内蔵したものだけを使う。
extension ColorFlow.Output {
    init(_ signal:VideoSignal) { self = signal.hdr ? .hdr : signal == .p3 ? .p3 : .sdr }
    /// 出力の表が返す符号値の意味
    var space:CGColorSpace {
        switch self { case .sdr:ColorSpaces.video;case .p3:CGColorSpace(name:CGColorSpace.displayP3)!;case .hdr:VideoSignal.pq.space }
    }
}
extension Project {
    /// 撮影時の符号値のまま受け取って変換するクリップか
    func flowInput(_ clip:Clip) -> ColorTable? {
        guard let flow = colorFlow,flow.enabled,!flow.sources.isEmpty,let id = clip.renderedVideo == nil ? clip.mediaID : nil else { return nil }
        return flow.input(id)
    }
    var usesColorFlow:Bool { colorFlow.map { $0.enabled && !$0.sources.isEmpty } ?? false }
}
extension FrameRenderer {
    /// 入力の表。作業色空間への変換をはさまず、値をそのまま引く。
    func flowIn(_ image:CIImage,_ table:ColorTable) -> CIImage { raw(image,table) }
    /// 色を整え終えた ACEScct を、出力先の色にする
    func flowOut(_ image:CIImage,_ clip:Clip,_ plan:RenderPlan) -> CIImage {
        guard plan.project.flowInput(clip) != nil else { return image }
        let target = ColorFlow.Output(plan.master.color)
        guard let table = plan.project.colorFlow?.output(target) else { return image }
        let coded = raw(image,table)
        return coded.matchedToWorkingSpace(from:target.space) ?? coded
    }
    private func raw(_ image:CIImage,_ table:ColorTable) -> CIImage {
        let f = CIFilter(name:"CIColorCube",parameters:["inputImage":image,"inputCubeDimension":table.size,"inputCubeData":table.data,"inputExtrapolate":false])
        return f?.outputImage ?? image
    }
}

public extension ColorFlow {
    static let working = "ACEScct"
    /// 撮影素材に使える色空間。表示用や作業用の空間は選択肢から外す。
    static let cameras = ["Apple Log","ARRI LogC3 (EI800)","ARRI LogC4","S-Log3 S-Gamut3.Cine","S-Log3 S-Gamut3","S-Log3 Venice S-Gamut3.Cine","S-Log3 Venice S-Gamut3",
                          "V-Log V-Gamut","CanonLog2 CinemaGamut D55","CanonLog3 CinemaGamut D55","BMDFilm WideGamut Gen5","DaVinci Intermediate WideGamut",
                          "Log3G10 REDWideGamutRGB","D-Log D-Gamut","Camera Rec.709",working,"ACEScg","ACES2065-1"]
    /// 素材の台帳・ファイル名・記録された伝達特性から、確かなものだけを候補にする
    static func guess(_ m:MediaItem,transfer:String? = nil) -> String? {
        let text = ([m.name,m.path.split(separator:"/").last.map(String.init) ?? ""]+(m.log?.fields ?? [])+Array((m.log?.columns ?? [:]).values)).joined(separator:" ").lowercased()
        let t = (transfer ?? "").lowercased()
        if t.contains("apple_log") || t.contains("applelog") || text.contains("apple log") || text.contains("applelog") { return "Apple Log" }
        let table:[(String,String)] = [("logc4","ARRI LogC4"),("logc3","ARRI LogC3 (EI800)"),("slog3.cine","S-Log3 S-Gamut3.Cine"),("s-log3","S-Log3 S-Gamut3.Cine"),("slog3","S-Log3 S-Gamut3.Cine"),
            ("v-log","V-Log V-Gamut"),("vlog","V-Log V-Gamut"),("c-log2","CanonLog2 CinemaGamut D55"),("clog2","CanonLog2 CinemaGamut D55"),("c-log3","CanonLog3 CinemaGamut D55"),
            ("clog3","CanonLog3 CinemaGamut D55"),("log3g10","Log3G10 REDWideGamutRGB"),("d-log","D-Log D-Gamut"),("acescct",working)]
        return table.first { text.contains($0.0) }?.1
    }
    private static let identity:ColorTable = {
        let n = 33;var v = [Float]();v.reserveCapacity(n*n*n*4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n { v += [Float(r)/32,Float(g)/32,Float(b)/32,1] } } }
        return ColorTable("",size:n,data:v.withUnsafeBufferPointer { Data(buffer:$0) })
    }()
    private static func destination(_ o:Output,_ v:Version) -> (String,String) {
        switch (o,v) {
        case (.sdr,.aces20):("Rec.1886 Rec.709 - Display","ACES 2.0 - SDR 100 nits (Rec.709)")
        case (.p3,.aces20):("Display P3 - Display","ACES 2.0 - SDR 100 nits (P3 D65)")
        case (.hdr,.aces20):("Rec.2100-PQ - Display","ACES 2.0 - HDR 1000 nits (P3 D65)")
        case (.sdr,.aces13):("Rec.1886 Rec.709 - Display","ACES 1.0 - SDR Video")
        case (.p3,.aces13):("Display P3 - Display","ACES 1.0 - SDR Video")
        case (.hdr,.aces13):("Rec.2100-PQ - Display","ACES 1.1 - HDR Video (1000 nits & Rec.2020 lim)")
        }
    }
    /// 使っている色空間の表をそろえる。OCIO は表を作るときだけ動かし、再生と書き出しには要らない。
    func prepared(progress:@escaping @Sendable (String)->Void = { _ in }) async throws -> ColorFlow {
        var result = self
        let config = try await OpenColor.inspect(version == .aces20 ? OpenColor.studio : OpenColor.legacy)
        let mark = version.label
        for name in Set(sources.values) where inputs[name]?.title.hasPrefix(mark) != true {
            progress("\(name) の表を作っています")
            // 作業用の空間そのものは変換しない
            var t = name == Self.working ? Self.identity : try await OpenColor.bake(config,from:name,display:"",view:"",outputSpace:Self.working,dimension:33)
            t.title = "\(mark) \(name)";result.inputs[name] = t
        }
        for o in Output.allCases where outputs[o.rawValue]?.title.hasPrefix(mark) != true {
            progress("\(o.label) の表を作っています")
            let (display,view) = Self.destination(o,version)
            var t = try await OpenColor.bake(config,from:Self.working,display:display,view:view,dimension:33)
            t.title = "\(mark) \(o.label)";result.outputs[o.rawValue] = t
        }
        let used = Set(sources.values)
        result.inputs = result.inputs.filter { used.contains($0.key) }
        try result.validate()
        return result
    }
}
