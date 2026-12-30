import AVFoundation
import CoreImage
import Foundation
import KomaCore

/// Use the custom compositor when video decoding is needed. On a fully generated timeline the
/// compositor's blank background track is only a playback clock. Render straight into a timed
/// buffer instead of decoding and seeking the stretched background.
final class ComposedSamples {
    let reader:AVAssetReader?
    private let decoded:AVAssetReaderVideoCompositionOutput?
    private let pool:CVPixelBufferPool?
    private let plan:RenderPlan
    private let size:CGSize
    private let range:CMTimeRange
    private let fps:FrameRate
    private var index=0
    private let count:Int
    init(exporter:Exporter,built:BuiltTimeline,plan:RenderPlan,size:CGSize,fps:FrameRate,range:CMTimeRange) throws {
        self.plan=plan;self.size=size;self.range=range
        self.fps=fps
        count=Int((range.duration.seconds*Double(fps)-1e-6).rounded(.up))
        if built.videoTracks.isEmpty {
            reader=nil;decoded=nil
            let attrs:[String:Any]=[kCVPixelBufferPixelFormatTypeKey as String:plan.master.pixel,
                                      kCVPixelBufferWidthKey as String:Int(size.width),kCVPixelBufferHeightKey as String:Int(size.height),
                                      kCVPixelBufferMetalCompatibilityKey as String:true,kCVPixelBufferIOSurfacePropertiesKey as String:[:]]
            var created:CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil,nil,attrs as CFDictionary,&created)==kCVReturnSuccess,created != nil else {
                throw ExportError.failed("合成用のメモリを確保できません。")
            }
            pool=created
        } else {
            let (src,out)=try exporter.videoReader(built,plan,size:size,fps:fps,range:range)
            pool=nil;reader=src;decoded=out
        }
    }
    func next() throws -> CMSampleBuffer? {
        if let decoded {
            let s=decoded.copyNextSampleBuffer()
            if s == nil,let r=reader,r.status == .failed { throw r.error ?? ExportError.failed("動画の読み取りに失敗しました。") }
            return s
        }
        guard index<count,let pool else { return nil }
        let renderer=plan.master.deep ? FrameRenderer.wide : FrameRenderer.shared
        let stamp=CMTimeAdd(range.start,fps.time(index))
        let frame=Double(plan.project.fps)*stamp.seconds
        let image=renderer.render(plan,frame:abs(frame-frame.rounded())<0.0001 ? frame.rounded() : frame,size:size) { _ in nil }
        var ref:CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&ref)==kCVReturnSuccess,let b=ref else { throw ExportError.failed("フレームを確保できません。") }
        let target=CIRenderDestination(pixelBuffer:b)
        target.colorSpace=plan.master.color.space
        target.alphaMode=plan.master.alpha ? .premultiplied : .none
        plan.master.color.tag(b)
        let task=try renderer.context.startTask(toRender:image,to:target)
        _=try task.waitUntilCompleted()
        var format:CMVideoFormatDescription?,sample:CMSampleBuffer?
        let d=CMTimeMinimum(fps.time(1),CMTimeSubtract(range.end,stamp))
        var info=CMSampleTimingInfo(duration:d,presentationTimeStamp:stamp,decodeTimeStamp:.invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator:nil,imageBuffer:b,formatDescriptionOut:&format)==noErr,
              let format,CMSampleBufferCreateReadyWithImageBuffer(allocator:nil,imageBuffer:b,formatDescription:format,
                           sampleTiming:&info,sampleBufferOut:&sample)==noErr,let sample else { throw ExportError.failed("フレームに時刻を設定できません。") }
        index+=1
        return sample
    }
}
