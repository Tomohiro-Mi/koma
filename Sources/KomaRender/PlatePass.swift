import AVFoundation
import CoreImage
import KomaCore

/// Cache roto mattes, cutouts or a transparent repair layer. The source survives
/// every operation. A bounded queue holds only private copies of decoded images.
public struct PlatePass: Sendable {
    public enum Output:String, Identifiable, Sendable, CaseIterable {
        case repair = "前後のコマで修復", matte = "白黒マット", cutout = "切り抜き"
        public var id:String { rawValue }
    }
    public struct Settings:Sendable {
        public var output:Output = .repair
        public var radius = 6
        public var align = true
        public var lighting = true
        public var clean:URL?
        public var protect = 0.003
        public var strict = false
        public var work:Range<Int>?
        public init() {}
    }
    public struct Result:Sendable {
        public var item:MediaItem
        public let range:Range<Int>
        public let fallback,unmatched:Int
        public let output:Output
    }
    public let clip:Clip
    public let range:Range<Int>
    public let radius:Int
    private let input:Project
    private let region:RegionEffect
    private let options:Settings
    public init(_ project:Project,clipID:UUID,region:RegionEffect,settings s:Settings) throws {
        guard var c = project.clip(clipID),let loc = project.locate(clipID),project.tracks[loc.track].kind == .video,
              c.isEnabled,!project.tracks[loc.track].isLocked,!project.tracks[loc.track].isHidden else {
            throw StudioError("表示中でロックのない映像クリップを選択してください。")
        }
        let bounds = (s.work ?? c.range).clamped(to:c.range)
        guard !bounds.isEmpty, s.output != .matte || bounds == c.range else { throw StudioError("マットではクリップ全体を指定してください。") }
        guard !region.inverse || s.output != .repair else { throw StudioError("修復には取り除く範囲を反転せずに指定してください。") }
        guard (0...60).contains(s.radius),(0...0.3).contains(s.protect),region.validPainting else { throw StudioError("参照範囲とブラシの設定を確認してください。") }
        let pixels = project.settings.width * project.settings.height
        guard pixels > 0, pixels <= 36_000_000 else { throw StudioError("画面サイズは 3,600 万画素以内にしてください。") }
        radius = s.output == .repair ? min(s.radius,max(1,(320*1024*1024/(pixels*8)-1)/2)) : 0
        var p = project
        c.rig.regions.removeAll { $0.id == region.id }
        p.tracks[loc.track].clips[loc.clip] = c
        // All underlying pictures are needed for a repair. For a subject cutout
        // and matte, isolate the selected layer and keep its rig sources.
        let links = Set(c.rig.links)
        for i in p.tracks.indices {
            p.tracks[i].isMuted = true
            if s.output != .repair {
                p.tracks[i].clips.removeAll { $0.id != clipID && !links.contains($0.layerKey) }
            } else if i > loc.track && p.tracks[i].kind == .video {
                p.tracks[i].isHidden = true
            }
        }
        input = p;clip = c;range = bounds;self.region = region;options = s
    }

    private struct Frame {
        let number:Int
        let image,mask:CIImage
        let exclusion:CIImage
        let motion:PlateMotion?
        let unmatched:Bool
    }
    private struct Candidate { let image:CIImage;let rank:Double }
    private func frame(_ source:CIImage,number:Int,size:CGSize) throws -> Frame {
        let ctx = FrameRenderer.shared
        let rect = CGRect(origin:.zero,size:size)
        guard let buf = PixelBuffers.make(Int(size.width),Int(size.height)) else { throw StudioError("作業用の画面を確保できません。") }
        ctx.context.render(source,to:buf,bounds:rect,colorSpace:ColorSpaces.srgb)
        let image = CIImage(cvPixelBuffer:buf,options:[.colorSpace:ColorSpaces.srgb])
        let seconds = clip.designTime(Double(number-clip.start),fps:input.fps)
        let shape = region.path.value(at:seconds)
        func make(_ strict:Bool) -> CIImage? {
            ctx.regionMask(shape,image,size,feather:region.feather,expand:region.expand,edits:region,time:seconds,requireSubject:strict)
        }
        let first = make(true)
        guard var mask = first ?? (options.strict ? nil : make(false)) else {
            throw StudioError("\(Timecode.smpte(number,fps:input.fps)) で被写体を特定できません。対象位置または輪郭を調整してください。")
        }
        if region.inverse { mask = mask.applyingFilter("CIColorInvert").cropped(to:rect) }
        let protection = 0.75 + (options.protect+region.feather*0.5)*min(size.width,size.height)
        var exclusion = mask, signature:PlateMotion?
        if options.output == .repair {
            exclusion = mask.clampedToExtent().applyingFilter("CIMorphologyMaximum",parameters:["inputRadius":min(100,protection)]).cropped(to:rect)
            let blank = try plate(image,exclusion,0,rect)
            signature = PlateMotion(blank,size:size)
        }
        return Frame(number:number,image:image,mask:mask,exclusion:exclusion,motion:signature,unmatched:first == nil)
    }
    private func plate(_ image:CIImage,_ mask:CIImage,_ offset:Double,_ rect:CGRect) throws -> CIImage {
        guard let kernel = Kernels.kernel("plateBlend") as? CIColorKernel,
              let clean = kernel.apply(extent:rect,arguments:[image,mask,offset]) else { throw StudioError("補完用の描画を準備できません。") }
        return clean
    }
    private func cleanPlate(_ size:CGSize) throws -> CIImage? {
        guard options.output == .repair,let url = options.clean else { return nil }
        guard let image = ImageStore.shared.image(url.path,maxPixel:Int(max(size.width,size.height))),
              abs(image.extent.width/image.extent.height-size.width/size.height) < 0.012 else {
            throw StudioError("参照画像には作品と同じ画面比の静止画を選んでください。")
        }
        return image.transformed(by:CGAffineTransform(scaleX:size.width/image.extent.width,y:size.height/image.extent.height))
            .cropped(to:CGRect(origin:.zero,size:size))
    }
    private func apply(_ center:Frame,others:[Frame],reference:CIImage?,size:CGSize) throws -> (image:CIImage,fallback:Bool) {
        let rect = CGRect(origin:.zero,size:size), empty = CIImage(color:.clear).cropped(to:rect)
        func masked(_ image:CIImage) -> CIImage {
            image.applyingFilter("CIBlendWithMask",parameters:["inputMaskImage":center.mask,"inputBackgroundImage":empty]).cropped(to:rect)
        }
        switch options.output {
        case .matte: return (center.mask,false)
        case .cutout: return (masked(center.image),false)
        case .repair: break
        }
        let blank = try plate(center.image,center.exclusion,0,rect)
        let k = min(1,384/max(size.width,size.height))
        let regionBox = region.path.value(at:clip.designTime(Double(center.number-clip.start),fps:input.fps)).bounds.rect(in:size)
        let spread = max(2,min(max(regionBox.width,regionBox.height)*0.44,min(size.width,size.height)*0.5))
        let small = blank.transformed(by:CGAffineTransform(scaleX:k,y:k),highQualityDownsample:true)
        func pass(_ factor:Double) -> CIImage {
            small.clampedToExtent().applyingGaussianBlur(sigma:max(1,k*spread*factor))
                .transformed(by:CGAffineTransform(scaleX:1/k,y:1/k)).cropped(to:rect)
        }
        guard let fill = Kernels.kernel("surroundFill") as? CIColorKernel,
              var patch = fill.apply(extent:rect,arguments:[pass(0.06),pass(0.31),pass(1.35),center.image]),
              let anchor = center.motion else { throw StudioError("修復レイヤーを準備できません。") }
        var candidates = [Candidate]()
        let opposite = others.filter{ $0.number != center.number && abs($0.number-center.number) <= radius }
        // Include the furthest neighbors as well as the closest ones. A moving
        // foreground may obscure the same spot in several consecutive frames.
        let gap = max(1,Int(ceil(Double(opposite.count)/8)))
        for (i,other) in opposite.enumerated() where i == 0 || i == opposite.count-1 || i%gap == 0 || abs(other.number-center.number) == 1 {
            guard let motion = other.motion,let match = anchor.align(motion,moving:options.align) else { continue }
            let dx = match.dx*size.width/Double(anchor.width),dy = match.dy*size.height/Double(anchor.height)
            let candidate = try plate(other.image,other.exclusion,options.lighting ? match.bias : 0,rect)
            let moved = candidate.transformed(by:CGAffineTransform(translationX:dx,y:dy)).cropped(to:rect)
            let rank = match.error + Double(abs(other.number-center.number))*0.4
            candidates.append(Candidate(image:moved,rank:rank))
        }
        for c in candidates.sorted(by:{$0.rank > $1.rank}) { patch = c.image.composited(over:patch).cropped(to:rect) }
        if let reference { patch = reference.composited(over:patch).cropped(to:rect) }
        return (masked(patch),candidates.isEmpty && reference == nil)
    }
    private func settings(_ frames:Range<Int>,limit:Double? = nil) -> ExportSettings {
        var s = ExportSettings()
        s.format = .prores; s.proRes = .rgba; s.transparent = true; s.range = frames; s.evensLoudness = false
        let size = input.settings.size
        if let limit,max(size.width,size.height) > limit {
            s.shortSide = max(2,Int((limit*min(size.width,size.height)/max(size.width,size.height)).rounded()))
        } else { s.shortSide = 0 }
        return s
    }
    public func preview(at f:Int,limit:Double = 800,showMask:Bool = false) async throws -> CGImage {
        let at = min(max(range.lowerBound,f),range.upperBound-1)
        let width = showMask ? 0 : radius
        let r = max(clip.start,at-width)..<min(clip.end,at+width+1)
        let stream = try await FrameStream.prepare(input,settings(r,limit:limit),master:MasterSignal(.standard,alpha:true))
        return try await MediaWork.perform { flag in
            var frames = [Frame]()
            try stream.scan(flag,progress:{ _ in }) { img,i in frames.append(try frame(img,number:i,size:stream.size)) }
            guard let center = frames.first(where:{$0.number == at}) else { throw ExportError.empty }
            let image:CIImage
            if showMask { image = center.mask }
            else {
                let out = try apply(center,others:frames,reference:cleanPlate(stream.size),size:stream.size)
                image = options.output == .repair ? out.image.composited(over:center.image) : out.image
            }
            guard let cg = FrameRenderer.shared.context.createCGImage(image,from:CGRect(origin:.zero,size:stream.size)) else { throw StudioError("確認画像を作れません。") }
            return cg
        }
    }


    public func write(to destination:URL,progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> Result {
        guard destination.pathExtension.lowercased() == "mov" else { throw StudioError("新しい .mov を指定してください。") }
        let stage = try DeliveryPath.prepare(destination,directory:false)
        defer { try? FileManager.default.removeItem(at:stage);AssetStore.shared.forget(stage.path) }
        let scan = max(clip.start,range.lowerBound-radius)..<min(clip.end,range.upperBound+radius)
        let stream = try await FrameStream.prepare(input,settings(scan),master:MasterSignal(.standard,alpha:true))
        let totals = try await MediaWork.perform { flag in
            let sink = try FrameSink(stage,size:stream.size,bitRate:0,codec:.proRes4444)
            var complete = false
            defer { if !complete { sink.cancel() } }
            let plate = try cleanPlate(stream.size)
            var frames = [Frame](), index = range.lowerBound, fallback = 0, missing = 0
            func emit() throws {
                try flag.check()
                guard let center = frames.first(where:{$0.number == index}) else { throw ExportError.empty }
                let result = try apply(center,others:frames,reference:plate,size:stream.size)
                guard let target = PixelBuffers.make(Int(stream.size.width),Int(stream.size.height)) else {
                    throw StudioError("保存用の画面を確保できません。")
                }
                FrameRenderer.shared.context.render(result.image,to:target,bounds:CGRect(origin:.zero,size:stream.size),colorSpace:ColorSpaces.video)
                try sink.append(target,at:Double(index-range.lowerBound)/Double(input.fps))
                if result.fallback { fallback += 1 }
                if center.unmatched { missing += 1 }
                index += 1
                while let first = frames.first,first.number < index-radius { frames.removeFirst() }
            }
            try stream.scan(flag,progress:{ progress($0*0.92) }) { img,i in
                frames.append(try frame(img,number:i,size:stream.size))
                while index+radius <= i,index < range.upperBound { try emit() }
            }
            while index < range.upperBound { try autoreleasepool { try emit() } }
            try sink.finish(Double(range.count)/Double(input.fps))
            complete = true
            return (fallback,missing)
        }
        guard var m = await MediaImporter.item(stage),m.kind == .video,!m.hasAudio,
              abs(m.duration*Double(input.fps)-Double(range.count)) < 0.51 else { throw StudioError("修復結果の長さを確認できません。") }
        m.path = destination.path;m.name = destination.deletingPathExtension().lastPathComponent
        m.bin = options.output == .repair ? "修復" : "マットと切り抜き"
        try DeliveryPath.finish(stage,to:destination)
        progress(1)
        return Result(item:m,range:range,fallback:totals.0,unmatched:totals.1,output:options.output)
    }

    /// The inserted layer is independently trimmable, transferable and removable.
    /// The region is retained, switched off, so an editor can later refine it.
    @discardableResult public func install(_ result:Result,in p:inout Project,place:Bool = true) throws -> UUID? {
        guard let loc = p.locate(clip.id), !p.tracks[loc.track].isLocked, result.range == range, result.output == options.output,
              !p.media.contains(where:{$0.id == result.item.id}), p.settings == input.settings else { throw StudioError("対象が変わりました。") }
        var out = p
        out.media.append(result.item)
        if !place || result.output == .cutout { p = out;return nil }
        var c = out.tracks[loc.track].clips[loc.clip]
        if let i = c.rig.regions.firstIndex(where:{$0.id == region.id}) {
            var saved = region;saved.enabled = false
            c.rig.regions[i] = saved
        }
        let title = result.output == .repair ? "修復レイヤー" : "固定マット"
        var patch = Clip(content:.media(result.item.id),start:range.lowerBound,duration:range.count,name:title)
        patch.audio.isMuted = true;patch.fit = .fit
        if result.output == .matte {
            guard c.rig.matte == nil else { throw StudioError("すでにマットが設定されています。既存のマットを外すか、素材だけを保存してください。") }
            c.rig.matte = LayerMatte(patch.id,mode:.luma)
        }
        patch.groupID = c.groupID ?? UUID();c.groupID = patch.groupID
        out.tracks[loc.track].clips[loc.clip] = c
        out.tracks.insert(Track(kind:.video,name:title,clips:[patch]),at:loc.track+1)
        try out.validateLayers()
        p = out
        return patch.id
    }
}

