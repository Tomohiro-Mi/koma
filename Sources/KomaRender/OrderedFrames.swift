import AVFoundation
import CoreImage
import KomaCore

extension FrameStream {
    /// Deliver in presentation order or in reverse. Decoders only seek once per
    /// block. Retain private BGRA images so the decoder's own pool never stalls.
    func ordered(_ flag:MediaWork.Cancellation,reverse:Bool,body:(CVPixelBuffer,Int) throws -> Void) throws {
        let w = Int(size.width), h = Int(size.height), rect = CGRect(origin:.zero,size:size)
        let context = FrameRenderer.shared.context
        func clone(_ source:CIImage) throws -> CVPixelBuffer {
            guard let copy = PixelBuffers.make(w,h) else { throw StudioError("追跡用メモリを確保できません。") }
            context.render(source,to:copy,bounds:rect,colorSpace:ColorSpaces.srgb)
            return copy
        }
        if !reverse {
            try scan(flag,progress:{_ in}) { src,idx in try body(clone(src),idx) }
            return
        }
        let block = min(60,max(2,48*1024*1024/max(1,w*h*4)))
        var end = range.upperBound
        while end > range.lowerBound {
            let start = max(range.lowerBound,end-block)
            let stream = FrameStream(p:p,settings:settings,master:master,range:start..<end,size:size,isolate:isolate)
            var frames = [(CVPixelBuffer,Int)]()
            try stream.scan(flag,progress:{ _ in }) { src,idx in frames.append((try clone(src),idx)) }
            while let (picture,idx) = frames.popLast() { try flag.check();try autoreleasepool { try body(picture,idx) } }
            end = start
        }
    }
}

