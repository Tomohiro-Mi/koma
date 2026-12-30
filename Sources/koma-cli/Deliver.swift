import Foundation
import KomaCore
import KomaRender

struct DeliverCLI {
    static let guide = """
    koma-cli deliver 作品.koma --out 保存先 --format h264|hevc|alpha|prores|gif|images|dnxhr|dnxhrmov|xdcam|av1|webm|hls|aac|wav|aiff|flac|mp3|opus
        [--preset 設定.komadelivery] [--short 1080] [--fps 30] [--ntsc] [--signal rec709] [--in 0 --out-frame 90]
        [--captions burn|clean|embed] [--include-hidden] [--metadata] [--sidecars] [--qc] [--watermark 文字]
        [--layout stereo|five|seven|stems] [--bits 24] [--profile hqx] [--prores 4444] [--alpha] [--no-normalize]
    koma-cli quality 作品.koma|動画.mov [--out report.json] [--csv findings.csv] [--full]
    koma-cli queue add 作品.koma --queue 場所 [--shared | --out 保存先] [同じ出力設定]
    koma-cli queue list|run|hold|retry|cancel|up|down --queue 場所 [--shared] [--once] [--id UUID]
    """
    let args:[String]
    func flag(_ k:String) -> Bool { args.contains("--"+k) }
    func value(_ k:String) throws -> String? {
        guard let i=args.firstIndex(of:"--"+k) else { return nil }
        guard args.indices.contains(i+1),!args[i+1].hasPrefix("--"),!args[i+1].isEmpty else { throw StudioError("--\(k) の値を指定してください。") }
        return args[i+1]
    }
    func number(_ k:String,_ initial:Int) throws -> Int {
        guard let raw=try value(k) else { return initial }
        guard let v=Int(raw) else { throw StudioError("--\(k) には整数が必要です。") }
        return v
    }
    func required(_ k:String) throws -> URL {
        guard let path=try value(k) else { throw StudioError("--\(k) にパスを指定してください。") }
        return URL(fileURLWithPath:path)
    }
    func selection(_ p:Project) throws -> Range<Int>? {
        if !flag("in") && !flag("out-frame") { return nil }
        let first=try number("in",0),last=try number("out-frame",p.duration)
        guard first>=0,last>first,last<=p.duration else { throw StudioError("コマ数で有効な範囲を指定してください。終点は範囲に含みません。") }
        return first..<last
    }
    func recipe(_ p:Project) throws -> OutputRecipe {
        var spec=OutputRecipe()
        if flag("preset") {
            let file=try required("preset")
            let data=try Data(contentsOf:file,options:.mappedIfSafe)
            guard data.count<=24*1024*1024 else { throw StudioError("設定ファイルが大きすぎます。") }
            spec=try JSONDecoder().decode(OutputRecipe.self,from:data)
        }
        guard let format=OutputRecipe.Format(rawValue:try value("format") ?? spec.format.rawValue),
              let signal=VideoSignal(rawValue:try value("signal") ?? spec.settings.signal.rawValue),
              let pro=ProResFlavor(rawValue:try value("prores") ?? spec.settings.proRes.rawValue),
              let layout=WaveLayout(rawValue:try value("layout") ?? spec.waveLayout.rawValue),
              let quality=ExportSettings.Quality(rawValue:try value("quality") ?? spec.settings.quality.rawValue) else { throw StudioError(Self.guide) }
        spec.format=format;spec.settings.signal=signal;spec.settings.proRes=pro;spec.waveLayout=layout
        spec.settings.quality=quality
        if let mode=try value("captions") {
            guard let captions=["clean":OutputRecipe.CaptionMode.clean,"burn":.burn,"embed":.embed][mode] else { throw StudioError(Self.guide) }
            spec.captions=captions
        }
        if let profile=try value("profile") {
            guard let entry=OutputRecipe.Profile(rawValue:"dnxhr_"+profile.lowercased()) else { throw StudioError("DNxHR は lb / sq / hq / hqx / 444 が使えます。") }
            spec.profile=entry
        }
        if let mark=try value("watermark") { var stamp=spec.settings.stamp ?? .init();stamp.text=mark;spec.settings.stamp=stamp }
        if flag("kbps") { spec.settings.kilobits=try number("kbps",16000) }
        spec.bits=try number("bits",spec.bits)
        if let text=try value("fps") { guard let rate=FrameRate(text) else { throw StudioError("--fps は 24、23.976 などで指定してください。") };spec.settings.fps=rate }
        spec.settings.shortSide=try number("short",spec.settings.shortSide)
        spec.settings.range=try selection(p)
        spec.settings.evensLoudness=spec.settings.evensLoudness && !flag("no-normalize")
        spec.settings.transparent=flag("alpha") || spec.settings.transparent
        spec.qc=flag("qc") || spec.qc;spec.metadata=flag("metadata") || spec.metadata
        spec.ntsc=flag("ntsc") || spec.ntsc;spec.sidecars=flag("sidecars") || spec.sidecars
        spec.includeHiddenCaptions=flag("include-hidden") || spec.includeHiddenCaptions
        spec.name=try value("name") ?? spec.name
        return spec
    }
    func quality(_ url:URL) async throws {
        let data:Data
        if url.pathExtension.lowercased() == "koma" {
            let p=try ProjectFile.load(url)
            var s=ExportSettings();s.range=try selection(p);s.shortSide=0
            var options=QualityAudit.Options();options.fullResolution=flag("full")
            let audit=try await QualityAudit.run(p,settings:s,options:options)
            if flag("csv") { try audit.csv.write(to:required("csv"),options:.withoutOverwriting) }
            data=try audit.json
        } else { data=try await DeliveryReadback.read(url).json }
        if flag("out") { try data.write(to:required("out"),options:.withoutOverwriting) }
        else { print(String(decoding:data,as:UTF8.self)) }
    }
    func run() async throws {
        guard args.count>1 else { throw StudioError(Self.guide) }
        if args[0]=="quality" { try await quality(URL(fileURLWithPath:args[1]));return }
        if args[0]=="deliver" {
            let p=try ProjectFile.load(URL(fileURLWithPath:args[1]))
            let dest=try required("out")
            try await recipe(p).write(p,to:dest)
            print(dest.path);return
        }
        let q=try RenderQueue(at:required("queue"),mode:flag("shared") ? .shared : .local)
        var id:UUID?
        if let raw=try value("id") {
            guard let valid=UUID(uuidString:raw) else { throw StudioError("--id の形式を確認してください。") }
            id=valid
        }
        switch args[1] {
        case "add":
            guard args.count>2 else { throw StudioError(Self.guide) }
            let p=try ProjectFile.load(URL(fileURLWithPath:args[2]))
            let url=q.mode == .local ? try required("out") : nil
            let job=try await q.submit(p,recipe:recipe(p),to:url,hold:flag("hold"))
            print(job.id.uuidString)
        case "list":
            let list=try q.list()
            for row in list.tickets { print(row.id.uuidString,row.state.rawValue,row.title,row.format.rawValue,row.detail) }
            if !list.unreadable.isEmpty { throw StudioError("未読 \(list.unreadable.count) 件") }
        case "run":
            let worker=try value("worker") ?? Host.current().localizedName ?? "Mac"
            var failures=0
            while let record=try await q.workOne(machine:worker,only:id) {
                print(record.id.uuidString,record.state.rawValue,record.state == .done ? q.destination(record).path : record.detail)
                if record.state != .done { failures+=1 }
                if flag("once") || id != nil { break }
            }
            if failures>0 { throw StudioError("\(failures) 件が完了しませんでした。") }
        default:
            guard let id,let action=["hold":RenderQueue.Command.pause,"retry":.resume,"cancel":.cancel,"up":.earlier,"down":.later][args[1]] else { throw StudioError(Self.guide) }
            try q.control(id,action)
        }
    }
}
