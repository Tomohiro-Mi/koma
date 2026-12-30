import CoreImage
import CryptoKit
import Foundation
import KomaCore

/// 映画館へ渡す DCP（SMPTE）と、配信会社へ渡す IMF（Application 2E）を作る。
/// 圧縮は OpenJPEG、MXF への格納は asdcplib。どちらもアプリに同梱し、外部へ通信しない。
public struct CinemaPackage:Codable,Sendable,Equatable {
    public enum Kind:String,Codable,CaseIterable,Sendable {
        case dcp,imf
        public var label:String { self == .dcp ? "DCP · 映画館" : "IMF · 配信マスター" }
    }
    public enum Frame:String,Codable,CaseIterable,Sendable {
        case flat,scope,full
        public var label:String {
            switch self { case .flat:"フラット 1.85";case .scope:"スコープ 2.39";case .full:"フル 1.90" }
        }
        var code:String { switch self { case .flat:"F";case .scope:"S";case .full:"C" } }
        public func size(fourK:Bool) -> CGSize {
            let k = fourK ? 2.0 : 1.0
            switch self {
            case .flat:return CGSize(width:1998*k,height:1080*k)
            case .scope:return CGSize(width:2048*k,height:858*k)
            case .full:return CGSize(width:2048*k,height:1080*k)
            }
        }
    }
    public enum Content:String,Codable,CaseIterable,Sendable {
        case feature,short,trailer,test,advertisement
        public var label:String {
            switch self { case .feature:"長編";case .short:"短編";case .trailer:"予告編";case .test:"テスト";case .advertisement:"広告" }
        }
        var code:String { switch self { case .feature:"FTR";case .short:"SHR";case .trailer:"TLR";case .test:"TST";case .advertisement:"ADV" } }
    }
    public enum Fit:String,Codable,CaseIterable,Sendable {
        case contain,cover
        public var label:String { self == .contain ? "全体を収める（余白は黒）" : "画面を埋める（端を切る）" }
    }
    public var kind:Kind = .dcp
    public var title = ""
    public var content:Content = .short
    public var frame:Frame = .flat
    public var fourK = false
    public var fit:Fit = .contain
    /// 画の明るさを決めたモニターのガンマ。暗い部屋の標準は 2.4、明るい部屋は 2.2。
    public var gamma = 2.4
    /// 作品の色域。DCP では P3 の色をそのまま残せる。
    public var wide = false
    /// IMF の信号。standard は Rec.709、pq は BT.2100 PQ
    public var signal:VideoSignal = .rec709
    public var language = "ja"
    public var territory = "JP"
    public var issuer = ""
    public var rating = ""
    /// IMF の映像の目標（Mbit/s）。0 は標準の値。DCP は規格の上限 250 で固定。
    public var megabits = 0
    public var range:Range<Int>?
    public init() {}

    public static var isAvailable:Bool { Tool.allCases.allSatisfy { $0.url != nil } }
    enum Tool:String,CaseIterable {
        case compress = "opj_compress",cinema = "asdcp-wrap",master = "as-02-wrap"
        var url:URL? { LocalProgram.find(rawValue,override:"KOMA_CINEMA_DIR") }
        func located() throws -> URL {
            guard let url else { throw StudioError("\(rawValue) が見つかりません。scripts/bundle-cinema.sh を実行したアプリで書き出してください。") }
            return url
        }
    }

    // MARK: 決まり

    /// DCP は 24 か 48 コマに合わせる。25 は 24 コマで映し、長さが 4% 伸びる。
    /// ビデオ系の 30 / 60 は時間を保ったまま 24 コマに間引く。
    static func timing(_ fps:FrameRate) -> (edit:FrameRate,play:FrameRate) {
        switch fps.base {
        case 24:(fps,24)
        case 25:(25,24)
        case 48:(fps,48)
        case 50:(25,24)
        default:(24,24)
        }
    }
    public func summary(_ p:Project) -> String {
        let size = output(p)
        let z = "\(Int(size.width)) × \(Int(size.height))"
        guard kind == .dcp else { return "\(z) · \(p.fps) fps · \(signal.label) · JPEG 2000 RGB" }
        let t = Self.timing(p.fps)
        var s = "\(z) · \(t.play) fps · X′Y′Z′ 12 bit"
        if p.fps == .film || p.fps == FrameRate(48,ntsc:true) { s += "。23.976 系の作品を 0.1% 速く映し、音も同じだけ詰めます" }
        else if t.edit.base == 25 { s += "。25 コマの作品を 24 コマで映すため、長さが 4% 伸び、音が約 0.7 半音下がります" }
        else if t.edit != p.fps { s += "。長さを保ったまま 24 コマに変換します。動きが少し粗くなります" }
        return s
    }
    public func output(_ p:Project) -> CGSize {
        if kind == .dcp { return frame.size(fourK:fourK) }
        return CGSize(width:fourK ? 3840 : 1920,height:fourK ? 2160 : 1080)
    }
    /// 完成品に要る空き容量の上限の目安
    public func estimatedBytes(_ p:Project) -> Int {
        let s = Double(range?.count ?? p.duration)/Double(p.fps)
        return Int(s*(Double(rate(fourK:fourK))*1_000_000/8+6*3*48000))
    }
    private func rate(fourK:Bool) -> Int {
        let top = kind == .dcp ? 250 : fourK ? 800 : 440
        return kind == .dcp ? top : megabits == 0 ? (fourK ? 600 : 300) : megabits.clamped(to:40...top)
    }
    public func check(_ p:Project) throws {
        guard !title.trimmingCharacters(in:.whitespaces).isEmpty else { throw StudioError("作品の題名を入力してください。") }
        guard (1.8...2.8).contains(gamma) else { throw StudioError("基準のガンマは 1.8〜2.8 です。") }
        guard language.range(of:#"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$"#,options:.regularExpression) != nil,
              territory.range(of:#"^[A-Za-z]{2}$"#,options:.regularExpression) != nil else { throw StudioError("言語は ja、地域は JP のように指定してください。") }
        if kind == .imf {
            guard [.rec709,.pq].contains(signal) else { throw StudioError("IMF は Rec.709 か BT.2100 PQ を選んでください。") }
            guard [24,25,30,50,60].contains(p.fps.base) else { throw StudioError("IMF は 23.976〜60 fps の標準レートで作成します。") }
        }
        if let span = range,span.isEmpty || span.lowerBound < 0 || span.upperBound > p.duration { throw StudioError("書き出し範囲が作品の外です。") }
        guard Double(range?.count ?? p.duration)/Double(p.fps) >= 1 else { throw StudioError("1 秒以上の範囲が必要です。") }
    }

    /// 映画館の一覧で見分けられる題名（デジタルシネマの命名規則に沿う）
    func contentTitle(date:Date) -> String {
        let latin = (title.applyingTransform(.toLatin,reverse:false)?.applyingTransform(.stripDiacritics,reverse:false) ?? title)
        let words = latin.components(separatedBy:CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").inverted)
        let short = String(words.map { $0.prefix(1).uppercased()+$0.dropFirst() }.joined().prefix(14))
        let day = DateFormatter();day.locale = Locale(identifier:"en_US_POSIX");day.calendar = Calendar(identifier:.gregorian);day.dateFormat = "yyyyMMdd"
        let lang = language.prefix { $0 != "-" }.uppercased()
        return [short.isEmpty ? "Untitled" : short,content.code+"-1",frame.code,lang+"-XX",territory.uppercased(),"51",fourK ? "4K" : "2K",day.string(from:date),"SMPTE","OV"].joined(separator:"_")
    }

    // MARK: 書き出し

    public struct Report:Sendable {
        public let frames:Int
        public let fps:FrameRate
        public let title:String
        public let clipped:Int
        /// 映像の実際の平均（Mbit/s）
        public let megabits:Double
    }
    @discardableResult
    public func write(_ project:Project,to folder:URL,note:@escaping @Sendable (String)->Void = { _ in },
                      progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> Report {
        try check(project)
        let tools = (compress:try Tool.compress.located(),cinema:try Tool.cinema.located(),master:try Tool.master.located())
        var p = project.renderTimeline
        var span = (range ?? 0..<p.duration).clamped(to:0..<p.duration)
        let edit = kind == .dcp ? Self.timing(p.fps).edit : p.fps
        let play = kind == .dcp ? Self.timing(p.fps).play : p.fps
        if edit != p.fps {
            let k = Double(edit)/Double(p.fps)
            span = Int((Double(span.lowerBound)*k).rounded())..<Int((Double(span.upperBound)*k).rounded())
            p.setFPS(edit)
            span = span.clamped(to:0..<p.duration)
        }
        guard !span.isEmpty else { throw ExportError.empty }
        let stage = try DeliveryPath.prepare(folder,directory:true)
        let fm = FileManager.default
        defer { try? fm.removeItem(at:stage) }
        // 圧縮したコマと MXF を同時に持つので、完成品の倍を見込む
        if let room = try? stage.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            let need = Int64(estimatedBytes(project))*2+1_500_000_000
            guard room > need else { throw StudioError("作業用に約 \(need/1_000_000_000+1) GB の空きが必要です。保存先を変えるか、範囲を分けてください。") }
        }
        let work = stage.appendingPathComponent(".work",isDirectory:true)
        let codes = work.appendingPathComponent("picture",isDirectory:true)
        try fm.createDirectory(at:codes,withIntermediateDirectories:true)

        var settings = ExportSettings()
        settings.shortSide = 0;settings.range = span
        let color:VideoSignal = kind == .dcp ? (wide ? .p3 : .rec709) : signal
        settings.signal = color
        let hasSound = ExportInspection(p,settings).hasAudio
        let base = try await FrameStream.prepare(p,settings,master:MasterSignal(color,fullPrecision:true),needAudio:hasSound)
        let canvas = output(p),aspect = p.settings.size
        let k = fit == .contain ? min(canvas.width/aspect.width,canvas.height/aspect.height) : max(canvas.width/aspect.width,canvas.height/aspect.height)
        func even(_ v:Double,_ limit:Double) -> Double { abs(v-limit) < 2 ? limit : (v/2).rounded()*2 }
        let picture = CGSize(width:even(aspect.width*k,canvas.width),height:even(aspect.height*k,canvas.height))
        let stream = FrameStream(p:base.p,settings:base.settings,master:base.master,range:base.range,size:picture)
        let bits = kind == .dcp ? 12 : signal.hdr ? 12 : 10
        let coder = PictureCoder(program:tools.compress,size:canvas,bits:bits,profile:profile(play),
                                 limit:Int(Double(rate(fourK:fourK))*1_000_000/8/Double(play)),
                                 convert:kind == .dcp ? .xyz(gamma:gamma,wide:wide) : .rgb(signal))
        note("映像を JPEG 2000 に圧縮しています")
        let average = try await MediaWork.perform { flag in
            try coder.encode(stream,codes:codes,work:work,flag:flag) { progress($0*0.86) }
        }
        let ids = (picture:UUID(),sound:UUID(),cpl:UUID(),pkl:UUID(),map:UUID())
        let count = span.count
        let pictureName = "picture_\(ids.picture.short).mxf",soundName = "sound_\(ids.sound.short).mxf"
        note("映像を MXF に格納しています")
        try await MediaWork.perform { flag in
            let out = stage.appendingPathComponent(pictureName)
            if kind == .dcp {
                try LocalProgram.run(tools.cinema,args:["-L","-p",String(play.base),"-a",ids.picture.lower,codes.path,out.path],in:work,flag:flag,timeout:7200)
            } else {
                var args = ["-a",ids.picture.lower,"-r","\(play.timescale)/\(play.tick)","-A","16/9","-J","-l","0,0"]
                // IMF の色。3 は Rec.709、7 は BT.2100 PQ（SMPTE ST 2067-21）
                args += ["-c",signal.hdr ? "7" : "3","-R","-D",String(bits),"-t","0","-T",String((1<<bits)-1)]
                if signal.hdr { args += ["-o","0.005,1000","-O",".708,.292,.17,.797,.131,.046,.3127,.329"] }
                try LocalProgram.run(tools.master,args:args+[codes.path,out.path],in:work,flag:flag,timeout:7200)
            }
            try? FileManager.default.removeItem(at:codes)
        }
        progress(0.91)

        note("音声を作成しています")
        let mix = work.appendingPathComponent("mix.wav"),ready = work.appendingPathComponent("sound.wav")
        var clipped = 0
        if hasSound {
            clipped = try await AudioDelivery.wave(p,to:mix,layout:.five,bits:24,range:span) { progress(0.91+0.04*$0) }.clipped
        }
        // 1 コマあたりのサンプル数を規格どおりにそろえる
        let total = Int((Double(count)*48000/Double(play)).rounded(.up))
        let source = kind == .dcp ? 48000*Double(play)/Double(edit) : 48000
        try await MediaWork.perform { flag in
            try SoundConform.write(hasSound ? mix : nil,rate:source,frames:total,to:ready,flag:flag)
            let out = stage.appendingPathComponent(soundName)
            if kind == .dcp {
                try LocalProgram.run(tools.cinema,args:["-L","-p",String(play.base),"-a",ids.sound.lower,"-m","51(L,R,C,LFE,Ls,Rs)","-g",language,ready.path,out.path],in:work,flag:flag,timeout:3600)
            } else {
                try LocalProgram.run(tools.master,args:["-a",ids.sound.lower,"-r","\(play.timescale)/\(play.tick)","-m","51(L,R,C,LFE,Ls,Rs)","-g",language,
                                                        "--mca-audio-content-kind","PRM","--mca-audio-element-kind","FCMP","--mca-title",title,"--mca-title-version","Original",
                                                        ready.path,out.path],in:work,flag:flag,timeout:3600)
            }
        }
        progress(0.96)

        note("一覧と検査値を作成しています")
        let now = Date()
        let name = kind == .dcp ? contentTitle(date:now) : title
        let list = PackageList(spec:self,title:name,date:now,frames:count,fps:play,canvas:canvas,active:CGSize(width:min(canvas.width,picture.width),height:min(canvas.height,picture.height)),
                               samples:total,picture:.init(id:ids.picture,name:pictureName),sound:.init(id:ids.sound,name:soundName),
                               cpl:ids.cpl,pkl:ids.pkl,map:ids.map)
        try await MediaWork.perform { flag in try list.write(stage,flag:flag) }
        try fm.removeItem(at:work)
        try DeliveryPath.finish(stage,to:folder)
        note("");progress(1)
        return Report(frames:count,fps:play,title:name,clipped:clipped,megabits:Double(average)*8*Double(play)/1_000_000)
    }
    private func profile(_ play:FrameRate) -> [String] {
        if kind == .dcp { return fourK ? ["-cinema4K"] : ["-cinema2K",play.base == 48 ? "48" : "24"] }
        return ["-IMF",(fourK ? "4K" : "2K")+",mainlevel=\(fourK ? 6 : 5),sublevel=\(fourK ? 4 : 3),framerate=\(play.base)"]
    }
}

extension UUID {
    var lower:String { uuidString.lowercased() }
    var urn:String { "urn:uuid:"+lower }
    var short:String { String(lower.prefix(8)) }
}

/// 描いた 1 コマを規格の符号値にして、まとめて JPEG 2000 に圧縮する
struct PictureCoder:Sendable {
    enum Convert:Sendable { case xyz(gamma:Double,wide:Bool),rgb(VideoSignal) }
    let program:URL
    let size:CGSize
    let bits:Int
    let profile:[String]
    /// 1 コマの上限（バイト）
    let limit:Int
    let convert:Convert

    static let linearP3 = CIContext(options:[.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!,
                                             .workingFormat:CIFormat.RGBAh,.cacheIntermediates:false,.name:"koma.cinema"])
    /// 各コマの平均バイト数を返す
    func encode(_ stream:FrameStream,codes:URL,work:URL,flag:MediaWork.Cancellation,progress:@escaping @Sendable (Double)->Void) throws -> Int {
        let fm = FileManager.default,w = Int(size.width),h = Int(size.height)
        let converter = SignalTable(convert,bits:bits)
        let batch = max(1,min(24,320_000_000/(w*h*6))),total = stream.range.count
        let threads = max(1,min(8,ProcessInfo.processInfo.activeProcessorCount-2))
        var waiting = 0,done = 0,bytes = 0
        var raw = work.appendingPathComponent("raw-0",isDirectory:true)
        try fm.createDirectory(at:raw,withIntermediateDirectories:false)
        func flush() throws {
            guard waiting > 0 else { return }
            var args = ["-ImgDir",raw.path,"-OutFor","J2C","-F","\(w),\(h),3,\(bits),u"]+profile+["-threads",String(threads)]
            // 規格の上限いっぱいより小さくするときは、圧縮率で指定する
            let full = w*h*3*bits/8
            if profile.first == "-IMF" { args += ["-r",String(format:"%.4f",max(1,Double(full)/Double(limit)))] }
            try LocalProgram.run(program,args:args,in:work,flag:flag,timeout:Double(60+waiting*60))
            let made = try fm.contentsOfDirectory(at:raw,includingPropertiesForKeys:[.fileSizeKey]).filter { $0.pathExtension.lowercased() == "j2c" }
            guard made.count == waiting else { throw StudioError("JPEG 2000 に圧縮できないコマがありました。") }
            for file in made {
                bytes += try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                try fm.moveItem(at:file,to:codes.appendingPathComponent(file.deletingPathExtension().lastPathComponent+".j2c"))
            }
            done += waiting;waiting = 0
            try fm.removeItem(at:raw)
            raw = work.appendingPathComponent("raw-\(done)",isDirectory:true)
            try fm.createDirectory(at:raw,withIntermediateDirectories:false)
            progress(Double(done)/Double(total))
        }
        var pixels = [UInt16](repeating:0,count:w*h*4),planar = [UInt16](repeating:0,count:w*h*3)
        let area = CGRect(origin:.zero,size:size)
        let black = CIImage(color:CIColor(red:0,green:0,blue:0)).cropped(to:area)
        try stream.scan(flag,progress:{ _ in }) { image,frame in
            let moved = image.transformed(by:.init(translationX:((size.width-image.extent.width)/2).rounded()-image.extent.minX,
                                                   y:((size.height-image.extent.height)/2).rounded()-image.extent.minY)).composited(over:black).cropped(to:area)
            pixels.withUnsafeMutableBytes {
                Self.linearP3.render(moved,toBitmap:$0.baseAddress!,rowBytes:w*8,bounds:area,format:.RGBAh,colorSpace:converter.space)
            }
            converter.apply(pixels,to:&planar)
            let index = frame-stream.range.lowerBound
            let url = raw.appendingPathComponent(String(format:"%08d.rawl",index))
            try planar.withUnsafeBytes { try Data(bytesNoCopy:UnsafeMutableRawPointer(mutating:$0.baseAddress!),count:$0.count,deallocator:.none).write(to:url) }
            waiting += 1
            if waiting == batch { try flush() }
        }
        try flush()
        guard done == total else { throw StudioError("映像のコマ数が一致しません。") }
        return bytes/max(1,done)
    }
}

/// 半精度の線形光から整数の符号値へ。1 画素ごとの累乗を表で置き換える。
struct SignalTable:Sendable {
    let space:CGColorSpace
    private let input:[Float],output:[UInt16],matrix:[Float]?
    private static let steps = 65535

    init(_ convert:PictureCoder.Convert,bits:Int) {
        let top = Double((1<<bits)-1)
        let halves = (0...UInt16.max).map { Float(Float16(bitPattern:$0)) }
        func clean(_ v:Float) -> Double { v.isFinite ? Double(max(0,v)) : v > 0 ? 65504 : 0 }
        switch convert {
        case .xyz(let gamma,let wide):
            // 画面の符号値はそのままに、基準モニターで見える光を求める。coreMedia709 の曲線は 1.961 乗。
            space = CGColorSpace(name:wide ? CGColorSpace.extendedLinearDisplayP3 : CGColorSpace.extendedLinearSRGB)!
            input = halves.map { Float(pow(min(1,clean($0)),gamma/1.961)) }
            // 48 cd/m² の白を 52.37 cd/m² 基準で記録する（SMPTE ST 428-1）
            let k = Float(48/52.37)
            let m:[Float] = wide
                ? [0.4865709,0.2656677,0.1982173, 0.2289746,0.6917385,0.0792869, 0,0.0451134,1.0439444]
                : [0.4123908,0.3575843,0.1804808, 0.2126390,0.7151687,0.0721923, 0.0193308,0.1191948,0.9505322]
            matrix = m.map { $0*k }
            output = (0...Self.steps).map { UInt16((pow(Double($0)/Double(Self.steps),2/2.6)*top).rounded()) }
        case .rgb(let signal):
            matrix = nil
            if signal.hdr {
                // 符号値そのものを受け取り、整数にするだけでよい
                space = VideoSignal.pq.space
            } else { space = VideoSignal.rec709.space }
            input = halves.map { Float(sqrt(min(1,clean($0)))) }
            output = (0...Self.steps).map { let v = Double($0)/Double(Self.steps);return UInt16((v*v*top).rounded()) }
        }
    }
    func apply(_ pixels:[UInt16],to planar:inout [UInt16]) {
        let n = pixels.count/4,parts = 8,scale = Float(Self.steps)
        pixels.withUnsafeBufferPointer { src in planar.withUnsafeMutableBufferPointer { dst in
        input.withUnsafeBufferPointer { a in output.withUnsafeBufferPointer { b in
            nonisolated(unsafe) let dst = dst
            nonisolated(unsafe) let src = src
            nonisolated(unsafe) let a = a
            nonisolated(unsafe) let b = b
            DispatchQueue.concurrentPerform(iterations:parts) { part in
                for i in (n*part/parts)..<(n*(part+1)/parts) {
                    let r = a[Int(src[4*i])],g = a[Int(src[4*i+1])],u = a[Int(src[4*i+2])]
                    if let m = matrix {
                        let x = m[0]*r+m[1]*g+m[2]*u,y = m[3]*r+m[4]*g+m[5]*u,z = m[6]*r+m[7]*g+m[8]*u
                        dst[i] = b[Int(min(1,max(0,x)).squareRoot()*scale+0.5)]
                        dst[n+i] = b[Int(min(1,max(0,y)).squareRoot()*scale+0.5)]
                        dst[2*n+i] = b[Int(min(1,max(0,z)).squareRoot()*scale+0.5)]
                    } else {
                        dst[i] = b[Int(r*scale+0.5)];dst[n+i] = b[Int(g*scale+0.5)];dst[2*n+i] = b[Int(u*scale+0.5)]
                    }
                }
            }
        } } } }
    }
}
