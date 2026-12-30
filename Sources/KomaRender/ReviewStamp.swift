import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import KomaCore

/// Review marks are output settings, so the clean master, proxy and timeline are unaffected.
public struct ReviewStamp:Sendable,Codable,Equatable {
    public enum Corner:String,CaseIterable,Sendable,Codable {
        case upperLeft = "左上",upperRight = "右上",center = "中央",lowerLeft = "左下",lowerRight = "右下"
    }
    public var corner:Corner = .upperLeft
    public var text = ""
    public var title = false
    public var timecode = true
    public var sourceName = false
    public var sourceTime = false
    public var number = false
    public var opacity = 0.88
    public var height = 0.043
    public var background = true
    public var logo:Data?
    public var logoCorner:Corner = .upperRight
    public var logoHeight = 0.12
    public var logoOpacity = 0.85
    public init() {}

    public mutating func loadLogo(_ url:URL) throws {
        guard url.isFileURL,let img=CGImageSourceCreateWithURL(url as CFURL,nil),
              let cg=CGImageSourceCreateThumbnailAtIndex(img,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:1536] as CFDictionary) else { throw StudioError("ロゴ画像を読み取れません。") }
        let data=NSMutableData()
        guard let dest=CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil) else { throw StudioError("ロゴ画像を保存できません。") }
        CGImageDestinationAddImage(dest,cg,nil)
        guard CGImageDestinationFinalize(dest),data.length<12*1024*1024 else { throw StudioError("ロゴが大きすぎます。") }
        logo=data as Data
    }
    func label(_ plan:RenderPlan,_ frame:Double) -> String {
        let p=plan.project
        let current=max(0,Int(frame.rounded(.down)))
        var parts=[String]()
        if !text.isEmpty { parts.append(String(text.prefix(120))) }
        if title { parts.append(String(p.name.prefix(90))) }
        if timecode { parts.append(Timecode.smpte((p.settings.timecodeOffset ?? 0)+current,fps:p.fps)) }
        if number { parts.append("#\(current)") }
        if (sourceName || sourceTime),let clip=plan.rows.first?.clip(at:frame),clip.isEnabled {
            if sourceName { parts.append(String((clip.mediaID.flatMap { plan.media[$0]?.name } ?? clip.name).prefix(90))) }
            if sourceTime,clip.mediaID != nil {
                let time=clip.sourceTime(atLocal:frame-Double(clip.start),fps:p.fps)
                parts.append("SRC "+Timecode.smpte(p.frames(time),fps:p.fps))
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator:"  ·  ").replacingOccurrences(of:"\n",with:" ")
    }
}

final class ReviewRenderer:@unchecked Sendable {
    let stamp:ReviewStamp
    let logo:CIImage?
    private let cache=NSCache<NSString,CIImage>()
    init(_ stamp:ReviewStamp) {
        self.stamp=stamp
        if let data=stamp.logo,data.count<12*1024*1024,
           let src=CGImageSourceCreateWithData(data as CFData,nil),
           let image=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1536] as CFDictionary) {
            logo=CIImage(cgImage:image)
        } else { logo=nil }
        cache.countLimit=16;cache.totalCostLimit=16*1024*1024
    }
    func draw(_ frame:Double,plan:RenderPlan,picture:CIImage,size:CGSize) -> CIImage {
        let short=min(size.width,size.height),margin=short*0.035
        var result=picture
        func add(_ image:CIImage,_ corner:ReviewStamp.Corner,_ alpha:Double,height:Double) {
            let scale=min((size.width-2*margin)/max(1,image.extent.width),height/max(1,image.extent.height))
            let w=image.extent.width*scale,h=image.extent.height*scale
            let x:Double,y:Double
            switch corner {
            case .upperLeft:x=margin;y=size.height-margin-h
            case .upperRight:x=size.width-margin-w;y=size.height-margin-h
            case .lowerLeft:x=margin;y=margin
            case .lowerRight:x=size.width-margin-w;y=margin
            case .center:x=(size.width-w)*0.5;y=(size.height-h)*0.5
            }
            let overlay=image.transformed(by:.init(translationX:x.rounded(),y:y.rounded()).scaledBy(x:scale,y:scale),highQualityDownsample:true)
                .applyingFilter("CIColorMatrix",parameters:["inputAVector":CIVector(x:0,y:0,z:0,w:alpha.clamped(to:0...1))])
            result=overlay.composited(over:result)
        }
        if let logo { add(logo,stamp.logoCorner,stamp.logoOpacity,height:short*stamp.logoHeight.clamped(to:0.01...1)) }
        let title=stamp.label(plan,frame)
        if !title.isEmpty {
            let height=short*stamp.height.clamped(to:0.01...0.23)
            if let layer=type(title,pointSize:Int((height*1.3).rounded()).clamped(to:24...240)) {
                add(layer,stamp.corner,stamp.opacity,height:height*1.56)
            }
        }
        return result.cropped(to:CGRect(origin:.zero,size:size))
    }
    private func type(_ text:String,pointSize:Int) -> CIImage? {
        let key="\(pointSize)-\(text)" as NSString
        if let image=cache.object(forKey:key) { return image }
        let font=CTFontCreateWithName("Menlo-Bold" as CFString,Double(pointSize),nil)
        let attr=NSAttributedString(string:text,attributes:[
            .init(kCTFontAttributeName as String):font,
            .init(kCTForegroundColorAttributeName as String):CGColor(gray:1,alpha:1)])
        let line=CTLineCreateWithAttributedString(attr)
        var ascent:CGFloat=0,descent:CGFloat=0
        let width=CTLineGetTypographicBounds(line,&ascent,&descent,nil)
        let pad=ceil(Double(pointSize)*0.23),scale=min(1,12288/(width+4*pad))
        let w=max(1,Int(ceil((width+4*pad)*scale))),h=max(1,Int(ceil((ascent+descent+2*pad)*scale)))
        guard let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:ColorSpaces.srgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x:scale,y:scale)
        if stamp.background {
            ctx.setFillColor(CGColor(gray:0,alpha:0.72))
            ctx.fill(CGRect(x:0,y:0,width:width+4*pad,height:ascent+descent+2*pad))
        } else { ctx.setShadow(offset:CGSize(width:0,height:-1),blur:2,color:CGColor(gray:0,alpha:0.85)) }
        ctx.textPosition=CGPoint(x:2*pad,y:descent+pad)
        CTLineDraw(line,ctx)
        guard let bitmap=ctx.makeImage() else { return nil }
        let result=CIImage(cgImage:bitmap)
        cache.setObject(result,forKey:key,cost:w*h*4)
        return result
    }
}
