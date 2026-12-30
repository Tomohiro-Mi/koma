import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized) struct StudioRenderTests {
    private let size = CGSize(width: 320, height: 180)
    private func project(_ clip: Clip) -> Project {
        var p = Project(name: "Studio", settings: .init(width: 320, height: 180, fps: 30))
        p.tracks[1].clips = [clip]
        return p
    }

    private func rendered(_ clip: Clip, _ frame: Double = 32) -> CIImage {
        FrameRenderer.shared.render(RenderPlan(project(clip)), frame: frame, size: size) { _ in nil }
    }
    private func rgba(_ image: CIImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 320*180*4)
        FrameRenderer.shared.context.render(image, toBitmap: &bytes, rowBytes: 320*4, bounds: .init(origin: .zero, size: size), format: .RGBA8, colorSpace: ColorSpaces.srgb)
        return bytes
    }
    private func coverage(_ pixels: [UInt8]) -> Int {
        stride(from: 0, to: pixels.count, by: 4).filter { max(pixels[$0],pixels[$0+1],pixels[$0+2]) > 30 }.count
    }

    @Test func shapesHavePixels() throws {
        for kind in GraphicSpec.Kind.allCases {
            let clip = GraphicSpec(kind).clip(start: 0, duration: 60, fps: 30)
            let frame = rendered(clip, 39)
            #expect(coverage(rgba(frame)) > 50, "\(kind)")
            #expect(rgba(rendered(clip, 1)) != rgba(frame), "\(kind) が動かない")
        }
    }
    @Test func allMeshesAnimate() throws {
        try #require(Studio3D.shared.failure == nil, "\(Studio3D.shared.failure ?? "")")
        for kind in Model3D.Kind.allCases where kind != .obj {
            var o = Model3D(kind); o.x = 0.28
            let c = Scene3D(o).clip(start: 0, duration: 60)
            let a = rgba(rendered(c, 0)), b = rgba(rendered(c, 40))
            #expect(coverage(a) > 240 && a != b, "mesh \(kind) coverage = \(coverage(a))")
            #expect(a.first == 0)
        }
    }

    @Test func depthOrderAndLighting() throws {
        var red = Model3D(.cube), blue = Model3D(.cube)
        red.tint = RGBA(1,0,0); red.z = 0.9; blue.tint = RGBA(0,0,1); blue.z = -0.9
        var scene = Scene3D(red); scene.models = [red, blue]; scene.pitch = 0; scene.yaw = 0
        let center = (320*90+160)*4
        func draw() -> [UInt8] { rgba(rendered(Clip(content: .scene(scene), start: 0, duration: 60))) }
        let front = draw()
        scene.models.reverse()
        #expect(front == draw())
        #expect(front[center] > front[center+2] + 30)
        scene.intensity = 0
        #expect(front != draw())
        scene.yaw = 180
        let back = draw()
        #expect(back[center+2] > back[center] + 30)
    }

    @Test func objAndArchive() throws {
        let source = "v -1 -1 0\nv 1 -1 0\nv 1 1 0\nv -1 1 0\nvn 0 0 1\nf -4//1 -3//1 -2//1 -1//1"
        let obj = try ObjectMesh(data: Data(source.utf8), name: "quad")
        #expect(obj.triangleCount == 2)
        let clip = Scene3D(Model3D(.obj, mesh: obj)).clip(start: 0, duration: 80)
        let restored = try ProjectFile.decode(ProjectFile.encode(project(clip)))
        #expect(restored.tracks[1].clips == [clip])
        #expect(coverage(rgba(rendered(clip, 0))) > 1000)
        for bad in ["v nan 1 0", "f -1 0 2", "v 0 0 0\nf 1 1 1", "v 1 2 3\nf 1 2 3"] {
            #expect(throws: ObjectMesh.ReadError.self) { try ObjectMesh(data: Data(bad.utf8), name: "bad") }
        }
    }
    @Test func timeRangeContainsGraphicsAndMesh() async throws {
        var p = project(Scene3D(Model3D(.knot)).clip(start: 0, duration: 90))
        var g = GraphicSpec(.badge); g.primary = "試写"; g.secondary = "STUDIO"
        p.place(g.clip(start: 0, duration: 90, fps: 30), onTrack: nil)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        var settings = ExportSettings(); settings.shortSide = 180; settings.range = 30..<60
        try await Exporter().run(p, settings, to: url) { _ in }
        let asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        #expect(abs(seconds - 1) < 0.04)
        let gen = AVAssetImageGenerator(asset: asset)
        let frame = try await gen.image(at: .zero).image
        #expect(frame.width == 320 && frame.height == 180)
        let pixels = rgba(CIImage(cgImage: frame))
        #expect(coverage(pixels) > 1900)
        let ref = rgba(FrameRenderer.shared.render(RenderPlan(p), frame: 30, size: size) { _ in nil })
        let diff = zip(pixels,ref).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        #expect(Double(diff) / Double(ref.count) < 7)
    }
}
