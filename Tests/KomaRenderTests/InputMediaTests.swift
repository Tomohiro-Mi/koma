import Foundation
import AVFoundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(4))) struct InputMediaTests {
    let fm = FileManager.default
    func dir() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        return root
    }
    @Test(.enabled(if:InputMedia.available)) func multipleStreamsAndLanguage() async throws {
        let folder = try dir()
        defer { try? fm.removeItem(at:folder) }
        let movie = try await TimelineTests.source("stream-captions",seconds:1.5)
        let caption = folder.appendingPathComponent("subs.srt")
        try CaptionFormat.srt.write([.init(start:0.2,end:0.9,text:"テスト入力")]).write(to:caption)
        let file = folder.appendingPathComponent("カメラ A, [2]'s clip.mkv")
        try await MediaWork.perform { flag -> Void in
            let args = CodecBridge.safe+CodecBridge.fileOnly+["-i",movie.path,"-i",caption.path,"-map","0:v:0","-map","0:a:0","-map","0:a:0","-map","1:s:0","-metadata:s:s:0","language=jpn","-c","copy",file.path]
            try LocalProgram.run(CodecBridge.binary!,args:args,in:folder,flag:flag)
        }
        let src = try await InputMedia.inspect(file)
        #expect(src.videos.count == 1 && src.audio.count == 2 && src.captions.first?.language == "jpn")
        let subtitle = try #require(src.captions.first)
        let cues = try await src.extract(subtitle)
        #expect(cues.count == 1 && cues[0].text == "テスト入力")
        for format in InputMedia.Format.allCases {
            let out = folder.appendingPathComponent(format.rawValue+"."+format.suffix)
            let item = try await src.transcode(to:out,format:format)
            let n = try await AVURLAsset(url:out).loadTracks(withMediaType:.audio).count
            print("Koma: MKV →",format.rawValue,item.width,n,item.duration)
            #expect(item.kind == (format.audio ? .audio : .video))
            #expect(item.duration > 1.35 && item.duration < 1.65 && n == (format.audio ? 1 : 2))
        }
        let target = folder.appendingPathComponent("only.mov")
        _ = try await src.transcode(to:target,format:.prores,sound:src.audio[1].id)
        #expect(try await AVURLAsset(url:target).loadTracks(withMediaType:.audio).count == 1)
        await #expect(throws:StudioError.self) { _ = try await src.transcode(to:target,format:.prores) }
        let playlist = folder.appendingPathComponent("list.mov")
        try Data("ffconcat version 1.0\nfile 'missing.mov'\n".utf8).write(to:playlist)
        await #expect(throws:StudioError.self) { _ = try await InputMedia.inspect(playlist) }
        await #expect(throws:StudioError.self) { _ = try await src.extract() }
        let end = folder.appendingPathComponent("changed.mov")
        try Data([0,1,2]).write(to:file)
        await #expect(throws:StudioError.self) { _ = try await src.transcode(to:end,format:.lt) }
        #expect(!fm.fileExists(atPath:end.path))
    }
    @Test(.enabled(if:InputMedia.available && ProcessInfo.processInfo.environment["KOMA_INPUT_SET"] != nil)) func deliveredMedia() async throws {
        let folder = try dir()
        defer { try? fm.removeItem(at:folder) }
        let base = URL(fileURLWithPath:ProcessInfo.processInfo.environment["KOMA_INPUT_SET"]!)
        for name in ["h264/Master.mp4","webm/Master.webm","dnxhr/Master.mxf","xdcam/Master.mxf"] {
            let src = try await InputMedia.inspect(base.appendingPathComponent(name))
            print("Koma: input",name,src.videos.count,src.audio.count,src.captions.count,src.timecode ?? "—")
            #expect(!src.videos.isEmpty && !src.audio.isEmpty)
            if name.hasSuffix("mxf") {
                let url = folder.appendingPathComponent(UUID().uuidString+".mov")
                let m = try await src.transcode(to:url,format:.lt)
                print("Koma: MXF duration",src.duration,"→",m.duration)
                #expect(abs(src.duration-1.6)<0.005 && abs(m.duration-src.duration)<0.002)
                let reloaded = try await InputMedia.inspect(url)
                #expect(reloaded.timecode == src.timecode)
            } else {
                #expect(src.captions.count == 2)
                for stream in src.captions {
                    let cues = try await src.extract(stream)
                    #expect(!cues.isEmpty && cues[0].end <= 1.65)
                }
            }
        }
    }
}
