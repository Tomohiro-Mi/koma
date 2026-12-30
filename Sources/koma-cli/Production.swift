import Foundation
import KomaCore
import KomaRender

/// 映画の仕上げに使う操作
struct ProductionCLI {
    static let commands:Set<String> = ["dcp","imf","changes","atmos","raw"]
    static let guide = """
    koma-cli dcp|imf 作品.koma --out 新規フォルダ --title 題名 [--frame flat|scope|full] [--4k] [--kind feature|short|trailer|test]
        [--fill] [--gamma 2.4] [--p3] [--signal rec709|pq] [--language ja] [--territory JP] [--issuer 名前] [--mbps 300] [--in 0 --out-frame 240]
    koma-cli changes 前の版.koma 今の版.koma --out 変更リスト.csv|変更.edl
    koma-cli atmos 作品.koma --out 立体音響.wav [--in 0 --out-frame 240]        ADM BWF（7.1.2 ベッド＋オブジェクト）
    koma-cli raw 先頭.dng|素材.R3D|素材.mxf --out 現像.mov [--fps 23.976] [--exposure 0] [--kelvin 5600] [--rec709]
    """
    let args:[String]
    private func flag(_ k:String) -> Bool { args.contains("--"+k) }
    private func value(_ k:String) -> String? { args.firstIndex(of:"--"+k).flatMap { args.indices.contains($0+1) ? args[$0+1] : nil } }
    func run() async throws {
        guard args.count > 1,let out = value("out") else { throw StudioError(Self.guide) }
        let source = URL(fileURLWithPath:args[1]),target = URL(fileURLWithPath:out)
        switch args[0] {
        case "raw":
            let kind = CameraRaw.Kind.of(source)
            guard kind == .dng else { print("\(target.path)　\(try await CameraRaw.convert(source,kind:kind,to:target))");return }
            var v = RawDevelop()
            v.scene = !flag("rec709");v.exposure = value("exposure").flatMap(Double.init) ?? 0;v.temperature = value("kelvin").flatMap(Double.init)
            let s = try await CameraRaw.inspect(source)
            guard let fps = value("fps").map({ FrameRate($0) }) ?? s.fps ?? .film else { throw StudioError(Self.guide) }
            let clock = Date()
            try await ImageSeries.convert(s.files,fps:fps,missing:.hold,develop:v,to:target)
            print("\(s.files.count) コマ　\(fps) fps　\(v.scene ? "ACEScct" : "Rec.709")　\(String(format:"%.1f",Date().timeIntervalSince(clock))) 秒　\(target.path)")
        case "atmos":
            let p = try ProjectFile.load(source),a = value("in").flatMap(Int.init) ?? 0,b = value("out-frame").flatMap(Int.init) ?? p.duration
            guard a >= 0,b > a else { throw StudioError(Self.guide) }
            let r = try await SpatialMaster.write(p,to:target,range:a..<b)
            print("\(r.channels) ch　オブジェクト \(r.objects)　\(r.frames) サンプル　ピーク \(r.peak.map { String(format:"%.1f dBFS",$0) } ?? "無音")　\(target.path)")
        case "changes":
            guard args.count > 2 else { throw StudioError(Self.guide) }
            let old = try ProjectFile.load(source),new = try ProjectFile.load(URL(fileURLWithPath:args[2]))
            let list = try ChangeList.compare(old,new)
            let text = target.pathExtension.lowercased() == "edl" ? list.edl(title:new.name) : list.csv
            try Data(text.utf8).write(to:target,options:.withoutOverwriting)
            print("変更 \(list.changed.count) 件　\(target.path)")
        default:
            let p = try ProjectFile.load(source)
            var s = CinemaPackage()
            s.kind = args[0] == "imf" ? .imf : .dcp
            s.title = value("title") ?? p.name
            func pick<T:RawRepresentable>(_ k:String,_ now:T) throws -> T where T.RawValue == String {
                guard let raw = value(k) else { return now }
                guard let v = T(rawValue:raw) else { throw StudioError(Self.guide) }
                return v
            }
            s.frame = try pick("frame",s.frame);s.content = try pick("kind",s.content);s.signal = try pick("signal",s.signal)
            s.fourK = flag("4k");s.wide = flag("p3");s.fit = flag("fill") ? .cover : .contain
            s.gamma = value("gamma").flatMap(Double.init) ?? s.gamma
            s.language = value("language") ?? s.language;s.territory = value("territory") ?? s.territory;s.issuer = value("issuer") ?? ""
            s.megabits = value("mbps").flatMap(Int.init) ?? 0
            if flag("in") || flag("out-frame") {
                let a = value("in").flatMap(Int.init) ?? 0,b = value("out-frame").flatMap(Int.init) ?? p.duration
                guard a >= 0,b > a else { throw StudioError(Self.guide) }
                s.range = a..<b
            }
            let clock = Date(),r = try await s.write(p,to:target)
            print("\(r.title)　\(r.frames) コマ　\(r.fps) fps　映像 \(Int(r.megabits)) Mbit/s　\(String(format:"%.1f",Date().timeIntervalSince(clock))) 秒　\(target.path)")
            if r.clipped > 0 { print("音声の上限超過 \(r.clipped) サンプル。音量を下げて作り直してください。") }
        }
    }
}
