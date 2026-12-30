import Foundation
import AVFoundation
import CoreImage
import KomaCore

/// A fixed snapshot and the same compositor as the movie exporter. Decode each frame once.
struct FrameStream:Sendable {
    let p:Project
    let settings:ExportSettings
    let master:MasterSignal
    let range:Range<Int>
    let size:CGSize
    var isolate:UUID?
    var timeRange:CMTimeRange {
        return CMTimeRange(start:p.fps.time(range.lowerBound),duration:p.fps.time(range.count))
    }
    static func prepare(_ project:Project,_ settings:ExportSettings,master:MasterSignal? = nil,needAudio:Bool = false) async throws -> FrameStream {
        let p=project.renderTimeline
        var test = settings
        test.format = needAudio ? .prores : .gif;test.transparent=false;test.signal = .standard
        let inspection=ExportInspection(p,test)
        let dummy=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".png")
        try inspection.check(p,destination:dummy)
        let size=settings.size(for:p.settings)
        guard (2...16384).contains(size.width),(2...16384).contains(size.height),size.width*size.height <= 80_000_000 else {
            throw ExportError.failed("映像の解像度を確認してください。")
        }
        let bad=await CompositionBuilder.prepare(p)
        if let m=bad.first(where:{ inspection.required.contains($0.id) }) {
            throw ExportError.failed("「\(m.name)」を開けません。")
        }
        if needAudio { try CompositionBuilder.validateSound(p,range:settings.range) }
        await Refiner.run(p)
        try Task.checkCancellation()
        let span = (settings.range ?? 0..<p.duration).clamped(to:0..<p.duration)
        guard !span.isEmpty else { throw ExportError.empty }
        return FrameStream(p:p,settings:settings,master:master ?? settings.master,range:span,size:size)
    }
    func scan(_ flag:MediaWork.Cancellation,progress:@Sendable(Double)->Void,
              _ use:(CIImage,Int)throws->Void) throws {
        let built=CompositionBuilder.build(p)
        let plan=RenderPlan(p,layout:settings.layout,master:master,stamp:settings.stamp,isolate:isolate)
        if built.videoTracks.isEmpty {
            // No decoder is needed for titles, graphics, photos or 3D. Seeking into a short
            // time-stretched blank track can deadlock AVAssetReader even when it has no pixels to contribute.
            let renderer=master.deep ? FrameRenderer.wide : FrameRenderer.shared
            var mark = -1
            for (i,frame) in range.enumerated() {
                try flag.check()
                try autoreleasepool {
                    let image=renderer.render(plan,frame:Double(frame),size:size) { _ in nil }
                    try use(image,frame)
                }
                let next=(i+1)*500/range.count
                if next != mark { mark=next;progress(Double(next)/500) }
            }
            return
        }
        let (reader,output)=try Exporter().videoReader(built,plan,size:size,fps:p.fps,range:timeRange)
        let pending=VideoReadMonitor(reader,flag)
        defer { pending.end(); if reader.status == .reading { reader.cancelReading() } }
        var shown = -1
        for (i,frame) in range.enumerated() {
            try flag.check()
            try autoreleasepool {
                guard let s=output.copyNextSampleBuffer(),let b=s.imageBuffer else {
                    try flag.check()
                    throw reader.error ?? ExportError.failed("フレーム \(frame) を取得できません。")
                }
                let stamp=s.presentationTimeStamp.seconds*Double(p.fps)
                guard stamp.isFinite,abs(stamp-Double(frame))<0.49 else { throw ExportError.failed("フレーム \(frame) の時刻が一致しません。") }
                pending.received()
                try use(image(b),frame)
            }
            let mark=(i+1)*500/range.count
            if mark != shown { shown=mark;progress(Double(mark)/500) }
        }
        if reader.status == .failed { throw reader.error ?? ExportError.failed("映像を読み込めません。") }
        try flag.check()
    }
    func image(_ buffer:CVPixelBuffer) -> CIImage {
        CIImage(cvPixelBuffer:buffer,options:[.colorSpace:master.color.space])
    }
}

/// Write new deliveries next to their destination. Only publish a complete result.
enum DeliveryPath {
    static func prepare(_ destination:URL,directory:Bool) throws -> URL {
        let fm=FileManager.default
        let parent=destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard destination.isFileURL, !destination.lastPathComponent.isEmpty,
              ![".", ".."].contains(destination.lastPathComponent),!parent.path.isEmpty,
              destination.pathExtension.lowercased() != ProjectFile.fileExtension,
              fm.isWritableFile(atPath:parent.path) else { throw StudioError("書き込み可能な保存先を選んでください。") }
        guard !fm.fileExists(atPath:destination.path),(try? fm.destinationOfSymbolicLink(atPath:destination.path)) == nil else {
            throw StudioError("「\(destination.lastPathComponent)」はすでにあります。別の名前を選んでください。")
        }
        let suffix = !directory && !destination.pathExtension.isEmpty ? "."+destination.pathExtension : ""
        let stage=parent.appendingPathComponent(".koma-output-\(UUID())"+suffix,isDirectory:directory)
        if directory { try fm.createDirectory(at:stage,withIntermediateDirectories:false) }
        return stage
    }
    static func finish(_ stage:URL,to destination:URL) throws {
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath:destination.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.moveItem(at:stage,to:destination)
    }
    static func safeName(_ text:String) -> Bool {
        !text.isEmpty && text.utf8.count<=164 && !text.hasPrefix(".") &&
        !text.unicodeScalars.contains { $0 == "/" || $0 == ":" || CharacterSet.controlCharacters.contains($0) }
    }
}
/// AVAssetReader waits synchronously. Propagate cancellation even while it is waiting for input.
final class VideoReadMonitor:@unchecked Sendable {
    private let timer=DispatchSource.makeTimerSource(queue:DispatchQueue.global(qos:.utility))
    private let reader:AVAssetReader
    private let lock=NSLock()
    private var last=ProcessInfo.processInfo.systemUptime
    convenience init(_ reader:AVAssetReader,_ flag:MediaWork.Cancellation) {
        self.init(reader,stopped:{ (try? flag.check()) == nil })
    }
    init(_ reader:AVAssetReader,stopped:@escaping @Sendable ()->Bool) {
        self.reader=reader
        timer.schedule(deadline:.now()+0.3,repeating:0.3)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let stalled=self.lock.withLock { ProcessInfo.processInfo.systemUptime-self.last>90 }
            if stalled || stopped() {
                self.timer.cancel()
                if self.reader.status == .reading { self.reader.cancelReading() }
            }
        }
        timer.resume()
    }
    func received() { lock.withLock { last=ProcessInfo.processInfo.systemUptime } }
    func end() { timer.cancel() }
}
