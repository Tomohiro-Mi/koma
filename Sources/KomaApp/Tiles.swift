import AppKit
import CoreImage
import KomaCore
import KomaRender
import SwiftUI

/// 部品の見本を裏で描いて覚えておく
final class TileStore: @unchecked Sendable {
    static let shared = TileStore()
    private let cache: NSCache<NSString, CGImageBox> = { let c = NSCache<NSString, CGImageBox>(); c.countLimit = 1400; c.totalCostLimit = 112*1024*1024; return c }()
    final class CGImageBox { let image: CGImage; init(_ i: CGImage) { image = i } }
    /// 一度にたくさん頼まれても GPU を占有しないよう 2 本に絞る
    private let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 2; q.qualityOfService = .userInitiated; return q }()

    func hit(_ key: String) -> CGImage? { cache.object(forKey: key as NSString)?.image }
    func image(_ key: String, _ size: CGSize, _ draw: @escaping @Sendable () -> CIImage?) async -> CGImage? {
        if let h = hit(key) { return h }
        let op = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                queue.addOperation { [self] in
                    if op.isSet { return c.resume(returning: nil) }
                    let made = autoreleasepool { draw().flatMap { FrameRenderer.shared.cgImage($0, size: size) } }
                    if let made { cache.setObject(CGImageBox(made), forKey:key as NSString,cost:made.bytesPerRow*made.height) }
                    c.resume(returning: made)
                }
            }
        } onCancel: { op.set() }
    }
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return v }
        func set() { lock.lock(); v = true; lock.unlock() }
    }
}

/// 触れている間だけ動く見本
struct LiveTile: View {
    let key: String
    var size = CGSize(width: 224, height: 126)
    /// 止まっているときに見せる時刻と、繰り返しの長さ（秒）
    var still = 1.0
    var length = 2.0
    var fps = 15.0
    let draw: @Sendable (Double) -> CIImage?
    @State private var image: CGImage?
    @State private var hover = false

    var body: some View {
        ZStack {
            Rectangle().fill(Ink.canvas)
            if let image { Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill) }
        }
        .aspectRatio(size.width / size.height, contentMode: .fit).clipped()
        .onHover { hover = $0 }
        .task(id: key + (hover ? "+" : "")) {
            if !hover { if let i = await TileStore.shared.image("\(key)@s", size, { draw(still) }) { image = i }; return }
            let begin = Date()
            while !Task.isCancelled {
                let n = Int(Date().timeIntervalSince(begin) * fps) % max(1, Int(length * fps)), t = Double(n) / fps
                if let i = await TileStore.shared.image("\(key)@\(n)", size, { draw(t) }), !Task.isCancelled { image = i }
                try? await Task.sleep(for: .seconds(1 / fps))
            }
        }
    }
}

/// 名前つきの見本。クリックで追加、ドラッグでタイムラインへ。
struct PartTile<Content: View>: View {
    let part: Part
    let label: String
    var isOn = false
    @Environment(Editor.self) private var editor
    @ViewBuilder let content: Content
    @State private var hover = false
    var body: some View {
        Button { editor.add(part) } label: {
            VStack(alignment: .leading, spacing: 4) {
                content.clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(isOn ? Ink.mark : (hover ? Ink.dim : .clear), lineWidth: isOn ? 2 : 1))
                Text(label).font(.system(size: 11)).foregroundStyle(isOn ? Ink.mark : Ink.text).lineLimit(1).truncationMode(.tail)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .onDrag { NSItemProvider(object: part.token as NSString) }
        .help("\(label)（クリックで追加、ドラッグで好きな所へ）")
    }
}

/// 見本素材で組み立てた、テンプレートの実物
enum TemplatePreview {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var plans: [String: RenderPlan] = [:]
    static let samples: [MediaItem] = {
        let folder = CacheFolder.folder("sample-photos-v2")
        return (0..<24).compactMap { i in
            let month = i / 2, size = i % 5 == 3 ? CGSize(width: 480, height: 640) : CGSize(width: 720, height: 480)
            let url = folder.appendingPathComponent("\(i).jpg")
            if !FileManager.default.fileExists(atPath: url.path) {
                let z = i % 2 == 0 ? 1.0 : 1.3
                let image = SampleScenes.image(month, size: size).transformed(by: CGAffineTransform(translationX: size.width / 2, y: size.height / 2).scaledBy(x: i % 2 == 0 ? z : -z, y: z).translatedBy(x: -size.width / 2, y: -size.height / 2)).cropped(to: CGRect(origin: .zero, size: size))
                guard let cg = FrameRenderer.shared.cgImage(image, size: size), let d = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else { return nil }
                try? d.write(to: url)
            }
            var m = MediaItem(kind: .photo, path: url.path, name: "\(month + 1)月", width: Int(size.width), height: Int(size.height))
            m.createdAt = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: month + 1, day: 3 + (i % 2) * 14, hour: 10 + i % 8).date
            return m
        }
    }()

    static func plan(_ t: ProjectTemplate, theme: String? = nil, aspect: AspectPreset? = nil) -> RenderPlan {
        let key = "\(t.id)/\(theme ?? "")/\(aspect?.rawValue ?? "")"
        lock.lock(); defer { lock.unlock() }
        if let p = plans[key] { return p }
        var o = TemplateOptions(template: t); if let theme { o.themeID = theme }; if let aspect { o.aspect = aspect }
        o.targetSeconds = min(o.targetSeconds == 0 ? 60 : o.targetSeconds, 60)
        let p = RenderPlan(TemplateBuilder.build(t, items: samples, options: o) { MediaItem(kind: .audio, path: "", name: $0.name, duration: $1, hasAudio: false) })
        plans[key] = p
        return p
    }
    static func size(_ a: AspectPreset, long: Double = 320) -> CGSize {
        let s = a.size, k = long / Double(max(s.0, s.1))
        return CGSize(width: (Double(s.0) * k / 2).rounded() * 2, height: (Double(s.1) * k / 2).rounded() * 2)
    }
}

struct TemplateTile: View {
    let template: ProjectTemplate
    var theme: String?
    var aspect: AspectPreset?
    var long = 320.0
    var body: some View {
        let t = template, theme = theme, aspect = aspect, size = TemplatePreview.size(aspect ?? t.aspect, long: long)
        // 実物を 1.6 倍の速さで見せる
        LiveTile(key: "tpl/\(t.id)/\(theme ?? "")/\(aspect?.rawValue ?? "")/\(Int(long))", size: size, still: 1.7, length: 26, fps: 14) { time in
            let plan = TemplatePreview.plan(t, theme: theme, aspect: aspect)
            let f = min(time * 1.6 * Double(plan.project.fps), Double(max(1, plan.project.duration) - 1))
            return FrameRenderer.shared.render(plan, frame: f, size: size) { _ in nil }
        }
    }
}
