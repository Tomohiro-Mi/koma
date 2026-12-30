import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct SpatialRawTests {
    private static func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("cinema2-\(UUID())",isDirectory:true)
        try FileManager.default.createDirectory(at:d,withIntermediateDirectories:true);return d
    }
    /// 声と、右奥の天井へ動く効果音
    static func scene(_ dir:URL) async throws -> (Project,UUID) {
        var p = Project(name:"部屋 & <音>",settings:.init(width:320,height:180,fps:.film))
        var ids = [UUID]()
        for (n,role) in [AudioRole.voice,.effect,.effect].enumerated() {
            let u = dir.appendingPathComponent("s\(n).mov")
            try await SampleMedia.movie(u,size:.init(width:64,height:36),seconds:2.2,fps:.film,tone:[300,700,1100][n]) { _,s in CIImage(color:.gray).cropped(to:CGRect(origin:.zero,size:s)) }
            var m = try #require(await MediaImporter.item(u));m.kind = .audio
            p.media.append(m)
            var c = Clip(content:.media(m.id),start:0,duration:48,name:"音\(n)");c.audio.role = role;c.audio.ducksMusic = false;c.audio.volume = 0.5
            let t = p.addTrack(.audio)
            _ = p.place(c,onTrack:t);ids.append(c.id)
        }
        return (p,ids[2])
    }
    private static func chunks(_ d:Data) -> [String:Data] {
        var out = [String:Data](),at = 12
        while at+8 <= d.count {
            let name = String(decoding:d[at..<at+4],as:UTF8.self),n = Int(d[at+4..<at+8].withUnsafeBytes { $0.loadUnaligned(as:UInt32.self) })
            out[name] = Data(d[(at+8)..<min(d.count,at+8+n)]);at += 8+n+(n&1)
        }
        return out
    }
    @Test func objectsPlusBedKeepTheMix() async throws {
        let dir = try Self.folder();defer { try? FileManager.default.removeItem(at:dir) }
        var (p,clip) = try await Self.scene(dir)
        var o = SpatialObject("ヘリ & <1>",clip:clip);o.width = 0;o.points = [.init(frame:0,x:-1,y:1,z:0),.init(frame:40,x:1,y:-1,z:1)]
        p.spatial = SpatialMix();p.spatial?.objects = [o]
        // 送り先を左右そのままにすると、ベッド L/R ＋ オブジェクト ＝ 普通のステレオになる
        for r in AudioRole.allCases { p.mix[r].speakers = SpeakerSend() }
        let adm = dir.appendingPathComponent("a.wav"),flat = dir.appendingPathComponent("b.wav")
        let r = try await SpatialMaster.write(p,to:adm)
        try await AudioDelivery.wave(p,to:flat)
        #expect(r.channels == 12 && r.objects == 1 && r.frames == 96096)
        let a = Self.chunks(try Data(contentsOf:adm)),b = Self.chunks(try Data(contentsOf:flat))
        let x = try #require(a["data"]),y = try #require(b["data"]),chna = try #require(a["chna"]),xml = try #require(a["axml"])
        #expect(x.count == 96096*36 && y.count == 96096*6)
        #expect(chna.count == 4+12*40 && chna[0] == 12)
        func v(_ d:Data,_ i:Int) -> Int { let k = d.startIndex+3*i;return Int(Int32(bitPattern:UInt32(d[k])<<8|UInt32(d[k+1])<<16|UInt32(d[k+2])<<24)>>8) }
        var worst = 0,energy = 0
        for i in stride(from:0,to:96096,by:7) { for c in 0..<2 { worst = max(worst,abs(v(x,12*i+c)+v(x,12*i+10+c)-v(y,2*i+c)));energy = max(energy,abs(v(x,12*i+10+c))) } }
        #expect(worst <= 3,"\(worst)");#expect(energy > 100_000)
        let doc = try XMLDocument(data:xml)
        let blocks = try doc.nodes(forXPath:"//*[local-name()='audioChannelFormat'][@typeLabel='0003']").compactMap { $0 as? XMLElement }
        #expect(blocks.count == 2)
        // 区間はすき間も重なりもなく、最後が作品の長さに合う
        func ticks(_ s:String) -> Int { let q = s.split(whereSeparator:{ $0 == ":" || $0 == "." }).map { Int($0)! };return ((q[0]*60+q[1])*60+q[2])*100_000+q[3] }
        let list = blocks[0].elements(forName:"audioBlockFormat");var next = 0
        for e in list { #expect(ticks(e.attribute(forName:"rtime")!.stringValue!) == next);next += ticks(e.attribute(forName:"duration")!.stringValue!) }
        #expect(next == 96096*25/12 && list.count > 40)
        #expect(list.last?.elements(forName:"position").map { $0.stringValue! } == ["1.000000","-1.000000","1.000000"])
    }
    @Test func roomPannerKeepsPowerAndPlays() async throws {
        for (x,y,z) in [(0.0,1.0,0.0),(-1,1,0),(1,-1,1),(0.3,0.2,0.5),(-0.6,-0.7,0.9)] {
            let g = SpatialMaster.room(.init(frame:0,x:x,y:y,z:z));#expect(abs(g.reduce(0) { $0+$1*$1 }-1) < 1e-9,"\(x) \(y) \(z)");#expect(g[3] == 0)
        }
        #expect(SpatialMaster.room(.init(frame:0,x:0,y:1,z:0))[2] == 1)
        let dir = try Self.folder();defer { try? FileManager.default.removeItem(at:dir) }
        var (p,_) = try await Self.scene(dir)
        p.spatial = SpatialMix();p.spatial?.objects = [SpatialObject("効果",role:.effect)]
        let u = dir.appendingPathComponent("r.caf")
        try await SpatialMaster.write(p,to:u,range:0..<24,room:true)
        let f = try AVAudioFile(forReading:u)
        #expect(f.length == 48048 && f.fileFormat.channelCount == 12 && f.fileFormat.channelLayout?.layoutTag == kAudioChannelLayoutTag_Atmos_7_1_4)
    }
    @Test func objectRules() throws {
        var o = SpatialObject("a",role:.music);#expect(o.isValid)
        o.points = [.init(frame:0),.init(frame:10,x:1,y:-1,z:1)];#expect(o.position(at:5).x == 0.5 && o.position(at:5).y == 0 && o.position(at:99).z == 1)
        o.clip = UUID();#expect(!o.isValid)
        let old = try JSONDecoder().decode(SpeakerSend.self,from:Data(#"{"front":1,"center":0,"lfe":0,"rear":0,"side":0}"#.utf8));#expect(old.height == nil && old.valid)
    }

    /// 実際の話し声を聞き取り、台本の台詞に結び付ける。音声認識のモデルがある環境でだけ動かす。
    @Test(.enabled(if:ProcessInfo.processInfo.environment["KOMA_SPEECH_FILE"] != nil)) func spokenTakeFindsItsLine() async throws {
        let m = try #require(await MediaImporter.item(URL(fileURLWithPath:ProcessInfo.processInfo.environment["KOMA_SPEECH_FILE"]!)))
        var p = Project(name:"台本",settings:.init(width:320,height:180,fps:.film));p.media = [m]
        p.screenplay = Screenplay.parse("○ 砂浜（朝）\n太郎「もう一度、海へ行こう」\n花子「お茶を飲みますか」\n")
        let cues = try await Transcriber.transcribe(m,wordTimes:true) { _ in }
        let made0 = p.screenplay?.attach(m,cues);let take = try #require(made0),scene = p.screenplay!.scenes[0]
        #expect(take.spans.count == 1 && take.span(scene.dialogue[0].id)!.match > 0.7,"\(cues.map(\.text))")
        let made = try p.assembleScript(scene:scene.id);#expect(p.sequences.contains { $0.id == made })
    }

    // MARK: RAW

    static let patches:[[Double]] = [[0.18,0.18,0.18],[0.02,0.02,0.02],[0.72,0.72,0.72],[0.4,0.1,0.05],[0.05,0.3,0.08],[0.05,0.08,0.4]]
    /// 線形値の分かる 6 枚の色票を持つ、非圧縮の CinemaDNG
    static func dng(_ url:URL,w:Int = 384,h:Int = 216) throws {
        var px = Data()
        for y in 0..<h { for x in 0..<w { let c = y%2 == 0 && x%2 == 0 ? 0 : y%2 == 1 && x%2 == 1 ? 2 : 1;px.little(UInt16(512+patches[min(5,x*6/w)][c]*(16383-512))) } }
        var rows = [(Int,Int,Int,Data)]()
        func add(_ tag:Int,_ type:Int,_ v:[Int]) { var d = Data();for i in v { switch type { case 1:d.append(UInt8(i));case 3:d.little(UInt16(i));default:d.little(UInt32(bitPattern:Int32(i))) } };rows.append((tag,type,type == 10 || type == 5 ? v.count/2 : v.count,d)) }
        func text(_ tag:Int,_ s:String) { rows.append((tag,2,s.utf8.count+1,Data(s.utf8)+[0])) }
        add(254,4,[0]);add(256,4,[w]);add(257,4,[h]);add(258,3,[16]);add(259,3,[1]);add(262,3,[32803]);text(271,"KomaTest");text(272,"KomaTest RGGB");add(273,4,[0]);add(274,3,[1]);add(277,3,[1]);add(278,4,[h]);add(279,4,[px.count]);add(284,3,[1])
        add(33421,3,[2,2]);add(33422,1,[0,1,1,2]);add(50706,1,[1,4,0,0]);add(50707,1,[1,1,0,0]);text(50708,"KomaTest RGGB");add(50714,3,[512]);add(50717,4,[16383])
        add(50721,10,[32405,-15371,-4985,-9693,18760,416,556,-2040,10572].flatMap { [$0,10000] });add(50728,5,[1,1,1,1,1,1]);add(50778,3,[21]);add(51044,10,[24000,1001])
        rows.sort { $0.0 < $1.0 }
        let head = 8+2+12*rows.count+4;var extra = Data(),table = Data()
        for r in rows where r.3.count > 4 { extra.append(r.3);if r.3.count&1 == 1 { extra.append(0) } }
        let start = head+extra.count;var at = head
        for r in rows {
            table.little(UInt16(r.0));table.little(UInt16(r.1));table.little(UInt32(r.2))
            if r.0 == 273 { table.little(UInt32(start)) }
            else if r.3.count > 4 { table.little(UInt32(at));at += r.3.count+(r.3.count&1) }
            else { table.append(r.3);table.append(Data(count:4-r.3.count)) }
        }
        var d = Data("II".utf8);d.little(UInt16(42));d.little(UInt32(8));d.little(UInt16(rows.count));d.append(table);d.little(UInt32(0));d.append(extra);d.append(px)
        try d.write(to:url)
    }
    @Test func cinemaDNGBecomesACEScct() async throws {
        let dir = try Self.folder();defer { try? FileManager.default.removeItem(at:dir) }
        for i in 1...3 { try Self.dng(dir.appendingPathComponent(String(format:"A001_%04d.dng",i))) }
        let s = try await CameraRaw.inspect(dir.appendingPathComponent("A001_0001.dng"))
        #expect(s.files.count == 3 && s.fps == .film && s.files.size == CGSize(width:384,height:216))
        let movie = dir.appendingPathComponent("o.mov")
        try await ImageSeries.convert(s.files,fps:.film,missing:.error,develop:RawDevelop(),to:movie)
        let asset = AVURLAsset(url:movie),track = try #require(await asset.loadTracks(withMediaType:.video).first)
        let reader = try AVAssetReader(asset:asset),out = AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_64RGBAHalf])
        reader.add(out);#expect(reader.startReading())
        var buffer:CVPixelBuffer?;while buffer == nil,let b = out.copyNextSampleBuffer() { buffer = b.imageBuffer }
        let pixel = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixel,.readOnly);defer { CVPixelBufferUnlockBaseAddress(pixel,.readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(pixel)),row = CVPixelBufferGetBytesPerRow(pixel)
        // 線形 Rec.709 → AP1（ACEScg）、Bradford
        let m = [[0.6130974,0.3395231,0.0473795],[0.0701937,0.9163539,0.0134524],[0.0206156,0.1095697,0.8698147]]
        for (n,c) in Self.patches.enumerated() {
            let x = 384*n/6+32,p = (base+108*row).assumingMemoryBound(to:Float16.self)+4*x
            for ch in 0..<3 {
                let want = RawDevelop.encode(zip(m[ch],c).reduce(0) { $0+$1.0*$1.1 })
                #expect(abs(Double(p[ch])-want) < 0.006,"patch \(n) ch \(ch) \(p[ch]) \(want)")
            }
        }
    }
    @Test func makerToolArguments() throws {
        let a = CameraRaw.redArguments(URL(fileURLWithPath:"/x/A 1.R3D"),URL(fileURLWithPath:"/o"))
        #expect(a[1] == "/x/A 1.R3D" && a.contains("201") && a.last == "25")
        #expect(CameraRaw.arriArguments(URL(fileURLWithPath:"/x.mxf"),nil).last == "--ls-target-colorspaces")
        #expect(CameraRaw.Kind.of(URL(fileURLWithPath:"/a.ARX")) == .arri && CameraRaw.Kind.of(URL(fileURLWithPath:"/a.braw")) == .system)
    }
    /// 偽の REDline を使い、変換の流れと、失敗したときに何も残さないことを確かめる
    @Test func makerToolFlow() async throws {
        let dir = try Self.folder();defer { try? FileManager.default.removeItem(at:dir) }
        let bin = dir.appendingPathComponent("bin");try FileManager.default.createDirectory(at:bin,withIntermediateDirectories:true)
        let tool = bin.appendingPathComponent("REDline"),clip = dir.appendingPathComponent("a.R3D"),out = dir.appendingPathComponent("out.mov")
        try Data("raw".utf8).write(to:clip)
        func install(_ s:String) throws { try Data(s.utf8).write(to:tool);try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:tool.path) }
        try install("#!/bin/sh\nexit 3\n")
        await #expect(throws:(any Error).self) { try await CameraRaw.convert(clip,kind:.red,folder:bin.path,to:out) }
        #expect(!FileManager.default.fileExists(atPath:out.path))
        try install("#!/bin/sh\ncp \"$2\" \"$4/$6.mov\"\n")
        #expect(try await CameraRaw.convert(clip,kind:.red,folder:bin.path,to:out) == "Log3G10 REDWideGamutRGB")
        #expect(try Data(contentsOf:out) == Data("raw".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath:dir.path).allSatisfy { !$0.hasPrefix(".koma") })
    }

    // MARK: 色管理とアナモルフィック

    private static func pixel(_ g:CGImage,_ x:Double,_ y:Double) -> [Int] {
        var b = [UInt8](repeating:0,count:4)
        let c = CGContext(data:&b,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .none
        c.draw(g,in:CGRect(x:-x*Double(g.width),y:-(1-y)*Double(g.height),width:Double(g.width),height:Double(g.height)))
        return b.map(Int.init)
    }
    @Test func scenePictureUsesTheOutputTable() async throws {
        let dir = try Self.folder();defer { try? FileManager.default.removeItem(at:dir) }
        try Self.dng(dir.appendingPathComponent("A_0001.dng"));try Self.dng(dir.appendingPathComponent("A_0002.dng"))
        let s = try await CameraRaw.inspect(dir.appendingPathComponent("A_0001.dng")),movie = dir.appendingPathComponent("o.mov")
        try await ImageSeries.convert(s.files,fps:.film,missing:.error,develop:RawDevelop(),to:movie)
        let m = try #require(await MediaImporter.item(movie))
        var p = Project(name:"色",settings:.init(width:384,height:216,fps:.film));p.media = [m]
        let i = p.tracks.firstIndex { $0.kind == .video } ?? p.addTrack(.video)
        _ = p.place(Clip(content:.media(m.id),start:0,duration:2,name:"a"),onTrack:i)
        var flow = ColorFlow();flow.sources[m.id] = ColorFlow.working
        flow = try await flow.prepared();p.colorFlow = flow
        let still = try await Exporter.still(p,frame:0),table = try #require(flow.output(.sdr))
        // 18% グレーと 72% 白の表の値を、直接引いた値と比べる
        for (n,x) in [(0,1.0/12),(1,3.0/12),(2,5.0/12)] {
            let code = RawDevelop.encode(Self.patches[n][0]),q = code*Double(table.size-1),k = Int(q)
            let look = table.data.withUnsafeBytes { raw in
                let f = raw.bindMemory(to:Float.self),at = { (j:Int) in Double(f[4*(j*(table.size*table.size+table.size+1))]) }
                return at(k)+(at(k+1)-at(k))*(q-Double(k))
            }
            // 表の値は BT.1886（2.4 乗）の映像信号。作業空間を経て sRGB の値になる。
            let got = Self.pixel(still,x,0.5)
            #expect(abs(got[0]-got[1]) <= 3 && abs(got[1]-got[2]) <= 3,"\(got)")
            #expect(got[1] > 0 && got[1] < 255 && look > 0 && look < 1)
            if n == 0 { #expect((85...130).contains(got[1]),"gray \(got) table \(look)") }
        }
        #expect(Self.pixel(still,5.0/12,0.5)[1] > Self.pixel(still,1.0/12,0.5)[1]+50)
        p.colorFlow?.enabled = false
        #expect(try await Self.pixel(Exporter.still(p,frame:0),1.0/12,0.5) != Self.pixel(still,1.0/12,0.5))
    }
    @Test func anamorphicFillsScope() async throws {
        let dir = try Self.folder();defer { try? FileManager.default.removeItem(at:dir) }
        let u = dir.appendingPathComponent("a.mov")
        try await SampleMedia.movie(u,size:.init(width:240,height:200),seconds:0.5,fps:24) { _,s in CIImage(color:CIColor(red:0.9,green:0.2,blue:0.1)).cropped(to:CGRect(origin:.zero,size:s)) }
        var m = try #require(await MediaImporter.item(u))
        var p = Project(name:"縦横",settings:.init(width:480,height:200,fps:24,background:.init(.solid,RGBA(0,0,1))))
        func still(_ squeeze:Double?) async throws -> CGImage {
            m.squeeze = squeeze;p.media = [m]
            for i in p.tracks.indices { p.tracks[i].clips = [] }
            let i = p.tracks.firstIndex { $0.kind == .video } ?? p.addTrack(.video)
            var c = Clip(content:.media(m.id),start:0,duration:8,name:"a");c.fit = .fit
            _ = p.place(c,onTrack:i)
            return try await Exporter.still(p,frame:2)
        }
        let blue = { (q:[Int]) in q[2] > 240 && q[0] < 20 && q[1] < 20 }
        #expect(blue(Self.pixel(try await still(nil),0.04,0.5)))
        #expect(!blue(Self.pixel(try await still(2),0.04,0.5)))
        #expect(m.aspect == 2.4)
    }
}
