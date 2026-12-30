import AppKit
import AVFoundation
import CoreImage
import KomaCore
import KomaRender
import SwiftUI

/// 調整用の棚を開いている間だけ AVPlayer が合成した画を読む。再レンダリングや書き出しは行わない。
@MainActor @Observable private final class ScopeProbe {
    private(set) var data: VideoScopes?
    private(set) var frame: Int?
    @ObservationIgnored private var pixels: CVPixelBuffer?

    func observe(_ play: Playback, fps: FrameRate) async {
        let tap = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        var observed: AVPlayerItem?
        defer { observed?.remove(tap) }
        while !Task.isCancelled {
            let current = play.player.currentItem
            if observed !== current {
                observed?.remove(tap)
                observed = current; data = nil; frame = nil; pixels = nil
                current?.add(tap)
                if !play.isPlaying, current != nil { play.seek(play.frame) }
            }
            if let item = observed, item.status == .readyToPlay {
                let time = item.currentTime()
                if time.isNumeric && (data == nil || tap.hasNewPixelBuffer(forItemTime: time)) {
                    var actual = CMTime.invalid
                    if let buffer = tap.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &actual) {
                        let report = await Task.detached(priority: .userInitiated) { VideoScopes.analyze(buffer) }.value
                        guard !Task.isCancelled else { break }
                        if item === play.player.currentItem, let report {
                            pixels = buffer; data = report
                            frame = Int(((actual.isNumeric ? actual.seconds : time.seconds)*Double(fps)).rounded())
                        }
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(play.isPlaying ? 85 : 110))
        }
    }
    func snapshot() -> NSImage? {
        guard let pixels else { return nil }
        let image = CIImage(cvPixelBuffer: pixels)
        let k = min(1, 2400/max(image.extent.width, image.extent.height))
        let scaled = image.transformed(by: .init(scaleX: k, y: k))
        guard let cg = FrameRenderer.shared.cgImage(scaled, size: scaled.extent.size) else { return nil }
        return NSImage(cgImage: cg, size: scaled.extent.size)
    }
}

struct ScopeShelf: View {
    @Environment(Editor.self) private var editor
    @State private var probe = ScopeProbe()
    @State private var savedFrame = 0

    var body: some View {
        @Bindable var editor = editor
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Button(editor.scopeReference == nil ? "基準を残す" : "比較を終了") {
                        if editor.scopeReference != nil { editor.scopeReference = nil }
                        else if let image = probe.snapshot(), let f = probe.frame {
                            editor.playback.pause(); editor.scopeReference = image
                            savedFrame = f; editor.scopeSplit = 0.5
                        }
                    }.buttonStyle(QuietButton(isOn: editor.scopeReference != nil)).disabled(probe.data == nil && editor.scopeReference == nil)
                    Spacer()
                    Text(probe.frame.map { Timecode.string(frame: $0, fps: editor.project.fps) } ?? "—")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Ink.dim)
                }
                if editor.scopeReference != nil {
                    HStack(spacing: 7) {
                        Text("左　基準").foregroundStyle(Ink.mark)
                        Slider(value: $editor.scopeSplit, in: 0...1).controlSize(.small).accessibilityLabel("比較の境界")
                        Text("現在　右")
                    }.font(.system(size: 11))
                        .help("左に保存したコマ（\(Timecode.string(frame: savedFrame, fps: editor.project.fps))）、右に現在の映像を表示します")
                }
                if let data = probe.data {
                    HStack {
                        Text("明るさの波形").fontWeight(.semibold)
                        Spacer()
                        Text(String(format: "平均  %.1f%%", 100*data.average)).foregroundStyle(Ink.dim).monospacedDigit()
                    }
                    plot(data.waveform, isWave: true).frame(height: 101)
                    HStack {
                        Text("RGB パレード").fontWeight(.semibold)
                        Spacer()
                        Text("R").foregroundStyle(Color(hex: 0xFF7D7D))
                        Text("G").foregroundStyle(Color(hex: 0x6AE799))
                        Text("B").foregroundStyle(Color(hex: 0x74AAFF))
                    }
                    plot(data.parade, isWave: false).frame(height: 88)
                    HStack(spacing: 12) {
                        vector(data.chroma).frame(maxWidth: 145).aspectRatio(1, contentMode: .fit)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("色相と彩度").fontWeight(.semibold)
                            Text("中心が無彩色").foregroundStyle(Ink.dim)
                            Divider()
                            Text("白付近").foregroundStyle(Ink.dim)
                            Text(String(format: "%.2f%%", data.nearWhite*100))
                            Text("黒付近").foregroundStyle(Ink.dim)
                            Text(String(format: "%.2f%%", data.nearBlack*100))
                        }.monospacedDigit().fixedSize()
                    }
                    Text("合成後のプレビューから測定。白付近は明るさ 99% 以上、黒付近は 1% 以下の点の割合です。比較中も現在の映像全体を測ります。")
                        .font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(editor.project.duration > 0 ? "プレビューの映像を待っています…" : "映像をタイムラインに置くと、明るさと色の分布を表示します。")
                        .foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(12).font(.system(size: 11.5))
        }
        .task(id: "\(editor.project.id)/\(editor.project.fps)") {
            let next = ScopeProbe()
            probe = next
            await next.observe(editor.playback, fps: editor.project.fps)
        }
        .onChange(of: editor.project.settings.aspect) { editor.scopeReference = nil }
        .onDisappear { editor.scopeReference = nil }
    }

    private func plot(_ image: CGImage, isWave: Bool) -> some View {
        HStack(spacing: 5) {
            VStack(alignment: .trailing, spacing: 0) {
                Text("100"); Spacer(); Text("50"); Spacer(); Text("0")
            }.font(.system(size: 9).monospacedDigit()).foregroundStyle(Ink.faint)
            Image(decorative: image, scale: 1).resizable()
                .overlay {
                    Canvas { gc, size in
                        var lines = Path()
                        for i in 0...4 {
                            let y = size.height * Double(i)/4
                            lines.move(to: CGPoint(x: 0, y: y)); lines.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        let divisions = isWave ? 4 : 3
                        for i in 1..<divisions {
                            let x = size.width * Double(i)/Double(divisions)
                            lines.move(to: CGPoint(x: x, y: 0)); lines.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        gc.stroke(lines, with: .color(.white.opacity(0.25)), lineWidth: 0.6)
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
    private func vector(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().aspectRatio(1, contentMode: .fit)
            .overlay {
                Canvas { gc, s in
                    let center = CGPoint(x: s.width/2, y: s.height/2)
                    var p = Path()
                    for scale in [0.25,0.5,0.75,1] {
                        let d = s.width*scale
                        p.addEllipse(in: CGRect(x: center.x-d/2, y: center.y-d/2, width: d, height: d))
                    }
                    p.move(to: CGPoint(x: center.x, y: 0)); p.addLine(to: CGPoint(x: center.x, y: s.height))
                    p.move(to: CGPoint(x: 0, y: center.y)); p.addLine(to: CGPoint(x: s.width, y: center.y))
                    gc.stroke(p, with: .color(.white.opacity(0.23)), lineWidth: 0.6)
                    for (x,y,color) in [(-0.115,-0.5,0xFA6969), (-0.385,0.454,0x6BE581),(0.5,0.046,0x659CFF),
                                        (0.115,0.5,0x5EDEEA), (0.385,-0.454,0xFF87E4),(-0.5,-0.046,0xF4D772)] {
                        let box = CGRect(x: center.x + x*s.width*0.75 - 2.5, y: center.y + y*s.height*0.75 - 2.5, width: 5, height: 5)
                        gc.stroke(Path(box), with: .color(Color(hex: color)), lineWidth: 1)
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
