import Foundation
import AVFoundation
import CoreImage
import Testing
@testable import KomaRender
@testable import KomaCore

@Suite(.serialized,.timeLimit(.minutes(3))) struct AlphaInputTests {
    static func plate(format:ExportSettings.Format,width:Int = 480) async throws -> MediaItem {
        let root = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        var p = TimelineTests.project([])
        p.settings.width = width; p.settings.height = width*9/16
        var g = GraphicSpec(.ellipse)
        g.width = 0.4; g.height = 0.4; g.gradient = false; g.fill = .white
        p.tracks[0].clips = [Clip(content:.graphic(g),start:0,duration:14)]
        var s = ExportSettings()
        s.shortSide = 0; s.evensLoudness = false; s.format = format; s.proRes = .rgba; s.transparent = true
        let target = root.appendingPathComponent("Alpha.mov")
        try await Exporter().run(p,s,to:target) { _ in }
        return try #require(await MediaImporter.item(target))
    }
    static func timeline(_ m: MediaItem) -> Project {
        var p = TimelineTests.project([m])
        p.settings.background.style = .solid; p.settings.background.colorA = RGBA(0.05,0.95,0.02)
        p.tracks[0].clips = [Clip(content:.media(m.id),start:0,duration:12)]
        return p
    }
    static func colors(_ image: CIImage) -> ([UInt8],[UInt8]) {
        let context = CIContext()
        func pixel(_ x:Int, _ y:Int) -> [UInt8] {
            var buf = [UInt8](repeating:0,count:4)
            context.render(image,toBitmap:&buf,rowBytes:4,bounds:CGRect(x:x,y:y,width:1,height:1),format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
            return buf
        }
        return (pixel(15,40),pixel(240,135))
    }
    @Test func flattenInSDRAndTenBitMaster() async throws {
        for format in [ExportSettings.Format.alpha,.prores] {
            let m = try await Self.plate(format:format)
            defer { try? FileManager.default.removeItem(at:m.url.deletingLastPathComponent()) }
            let p = Self.timeline(m)
            let asset = AVURLAsset(url:m.url)
            let t = try #require(try await asset.loadTracks(withMediaType:.video).first)
            let alpha = try await t.load(.mediaCharacteristics).contains(.containsAlphaChannel)
            for export in [ExportSettings.Format.h264,.prores] {
                var settings = ExportSettings()
                settings.signal = export == .prores ? .rec709 : .standard
                settings.shortSide = 0; settings.format = export; settings.transparent = false; settings.range = 0..<3
                let scan = try await FrameStream.prepare(p,settings)
                let read = try await MediaWork.perform { flag in
                    var samples = [([UInt8],[UInt8])]()
                    try scan.scan(flag,progress:{ _ in }) { frame,_ in samples.append(Self.colors(frame)) }
                    return samples
                }
                let (corner,center) = try #require(read.first)
                print("Koma: alpha plate",format.rawValue,"tag",alpha,"deep",scan.master.deep,corner,center)
                #expect(scan.master.deep == (export == .prores))
                #expect(read.count == 3)
                #expect(corner[1] > 195 && corner[0] < 65 && corner[2] < 65)
                #expect(center[0] > 200 && center[1] > 200 && center[2] > 200)
            }
        }
    }
}
