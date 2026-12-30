import CoreGraphics
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

/// 同梱の圧縮・格納プログラムがあるときだけ、実際に作って読み戻す。
@Suite(.serialized,.timeLimit(.minutes(3))) struct CinemaPackageTests {
    static func film(_ fps:FrameRate,seconds:Double = 1.5) -> Project {
        var p = Project(name:"試写",settings:.init(width:640,height:360,fps:fps))
        let n = Int(seconds*Double(fps))
        let i = p.tracks.firstIndex { $0.kind == .video } ?? p.addTrack(.video)
        _ = p.place(Clip(content:.background(BackgroundSpec(.solid,RGBA(1,1,1),RGBA(1,1,1))),start:0,duration:n,name:"白"),onTrack:i)
        return p
    }

    @Test func theatreWhiteAndPrimaries() {
        // SMPTE ST 428-1: 48 cd/m² の D65 白は X′Y′Z′ = 3883, 3960, 4092 付近
        let table = SignalTable(.xyz(gamma:2.4,wide:false),bits:12)
        let one = Float16(1).bitPattern,zero = Float16(0).bitPattern
        var out = [UInt16](repeating:9,count:6)
        table.apply([one,one,one,one, zero,zero,zero,one],to:&out)
        #expect(abs(Int(out[0])-3883) <= 2 && abs(Int(out[2])-3960) <= 2 && abs(Int(out[4])-4092) <= 3,"\(out)")
        #expect(out[1] == 0 && out[3] == 0 && out[5] == 0)
        // P3 の赤は Rec.709 の赤より広い
        let wide = SignalTable(.xyz(gamma:2.4,wide:true),bits:12)
        var red = [UInt16](repeating:0,count:3),narrow = red
        wide.apply([one,zero,zero,one],to:&red);table.apply([one,zero,zero,one],to:&narrow)
        #expect(red[0] > narrow[0] && red[2] == 0 && narrow[2] > 0)
        // 映画館の P3 原色（DCI の基準色 赤 2901, 2171, 100 と異なる白点なので Y だけ順序を確かめる）
        #expect(red[1] < red[0])
    }
    @Test func timingRules() {
        #expect(CinemaPackage.timing(.film).play == 24 && CinemaPackage.timing(.film).edit == .film)
        #expect(CinemaPackage.timing(25).play == 24 && CinemaPackage.timing(25).edit == 25)
        #expect(CinemaPackage.timing(30).edit == 24)
        #expect(CinemaPackage.timing(48).play == 48)
        var s = CinemaPackage();s.title = "夜の海 & <光>"
        let name = s.contentTitle(date:Date(timeIntervalSince1970:1_800_000_000))
        #expect(name.range(of:"^[A-Za-z0-9]{1,14}_SHR-1_F_JA-XX_JP_51_2K_2027[0-9]{4}_SMPTE_OV$",options:.regularExpression) != nil,"\(name)")
    }
    @Test func soundIsSqueezedExactly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cinema-\(UUID())",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        // 48048 サンプルの 1 kHz を、映写の 1 秒 48000 サンプルに詰める
        let source = dir.appendingPathComponent("a.wav"),out = dir.appendingPathComponent("b.wav")
        var data = try WaveHeader.make(names:["L","R","C","LFE","Ls","Rs"],mask:0x3f,bits:24,frames:480_480,origin:0,description:"t")
        for i in 0..<480_480 {
            for c in 0..<6 {
                let q = c == 0 ? Int(sin(Double(i)*2*Double.pi*1000/48000)*4_000_000) : 0
                data.append(UInt8(truncatingIfNeeded:q));data.append(UInt8(truncatingIfNeeded:q>>8));data.append(UInt8(truncatingIfNeeded:q>>16))
            }
        }
        try data.write(to:source)
        try await MediaWork.perform { try SoundConform.write(source,rate:48048,frames:480_000,to:out,flag:$0) }
        let result = try Data(contentsOf:out),body = result.suffix(480_000*18)
        #expect(result.count > body.count)
        var crossings = 0,last = 0,edge = 0
        body.withUnsafeBytes { raw in
            for i in 0..<480_000 {
                let v = Int(raw[i*18])|Int(raw[i*18+1])<<8|Int(Int8(bitPattern:raw[i*18+2]))<<16
                // 前後の微小な揺れは数えない
                if v > 200_000 { if last < 0 { crossings += 1 };last = 1;edge = i } else if v < -200_000 { last = -1;edge = i }
            }
        }
        #expect(abs(crossings-10010) <= 2,"\(crossings)")
        #expect(edge > 479_900,"終わりまで音がある \(edge)")
    }
    @Test(.enabled(if:CinemaPackage.isAvailable)) func packagesForTheatreAndStreaming() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cinema-\(UUID())",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        for kind in CinemaPackage.Kind.allCases {
            var s = CinemaPackage();s.title = "Test";s.kind = kind;s.content = .test
            let folder = dir.appendingPathComponent(kind.rawValue,isDirectory:true)
            let r = try await s.write(Self.film(.film,seconds:1.2),to:folder)
            #expect(r.frames == 28 && r.fps == (kind == .dcp ? 24 : .film))
            let names = try FileManager.default.contentsOfDirectory(atPath:folder.path).sorted()
            #expect(names.contains("ASSETMAP.xml") && names.contains("VOLINDEX.xml") && names.filter { $0.hasSuffix(".mxf") }.count == 2,"\(names)")
            #expect(!names.contains(".work"))
            for n in names where n.hasSuffix(".xml") {
                #expect(throws:Never.self) { try XMLDocument(contentsOf:folder.appendingPathComponent(n)) }
            }
        }
    }
}
