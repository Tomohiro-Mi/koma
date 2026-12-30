import Foundation
import AVFoundation
import CoreImage
import KomaCore

/// Editorial checks flag review candidates. Black, held photos, silence and fast cuts may all be intentional.
public struct QualityAudit:Codable,Sendable {
    public struct Options:Codable,Sendable,Equatable {
        public var picture=true
        public var sound=true
        public var text=true
        public var blackSeconds=0.12
        public var freezeSeconds=1.5
        public var silenceSeconds=1.5
        public var silenceDB = -55.0
        public var target=LoudnessTarget()
        public var fullResolution=false
        public init() {}
    }
    public struct Finding:Codable,Sendable,Identifiable,Equatable {
        public enum Kind:String,CaseIterable,Sendable,Codable {
            case missing="未接続",empty="空き枠",black="黒画面",white="白画面",staticFrame="静止",jump="短い明滅"
            case silence="無音",clipping="音割れ候補",phase="逆相候補",level="音量",peak="ピーク"
            case subtitle="字幕",overlap="字幕の重なり",flashCut="短いカット",timing="再生時間"
        }
        public var id=UUID()
        public var kind:Kind
        public var first:Int
        public var last:Int // exclusive
        public var note:String
        public init(_ kind:Kind,_ first:Int,_ last:Int,_ note:String) {
            self.kind=kind;self.first=first;self.last=max(first+1,last);self.note=note
        }
    }
    public var title:String
    public var fps:FrameRate
    public var offset:Int
    public var frames:Range<Int>
    public var pictureFrames=0
    public var soundSamples=0
    public var lufs:Double?
    public var truePeak:Double?
    public var dynamicRange:Double?
    public var shortTerm:Double?
    public var findings=[Finding]()
    public var truncated=false
    public var options:Options
    public var identified:Int { findings.count }
    public var resolvedFile:String?
    public var pictureWidth:Int?
    public var pictureHeight:Int?

    public func stamp(_ frame:Int) -> String { Timecode.smpte(offset+frame,fps:fps) }
    public var csv:Data {
        func quoted(_ raw:String) -> String {
            var text=raw
            if let first=text.first,"=+-@\t\r".contains(first) { text="'"+text }
            return "\""+text.replacingOccurrences(of:"\"",with:"\"\"")+"\""
        }
        let table=findings.map { f in
            [f.kind.rawValue,stamp(f.first),stamp(f.last),String(f.first),String(f.last),f.note].map(quoted).joined(separator:",")
        }
        return Data(("\u{feff}内容,開始,終了（次のコマ）,開始フレーム,終了フレーム,メモ\r\n"+table.joined(separator:"\r\n")+"\r\n").utf8)
    }
    public var json:Data { get throws {
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(self)
    }}
    public func mark(_ p:inout Project,kinds:Set<Finding.Kind> = Set(Finding.Kind.allCases)) -> Int {
        var keys=Set(p.markers.map { "\($0.frame) \($0.name)" })
        var added=0
        for item in findings where kinds.contains(item.kind) && item.first<p.duration {
            let title="QC \(item.kind.rawValue)　"+String(item.note.prefix(88))
            if keys.insert("\(item.first) \(title)").inserted {
                p.markers.append(.init(frame:item.first,kind:.note,name:title));added+=1
            }
        }
        p.markers.sort { $0.frame<$1.frame }
        return added
    }
    mutating func add(_ value:Finding) {
        if findings.count<10000 { findings.append(value) } else { truncated=true }
    }
    mutating func sort() {
        findings.sort { a,b in a.first == b.first ? a.kind.rawValue < b.kind.rawValue : a.first<b.first }
    }
    private mutating func examine(_ p:Project) {
        let r=frames
        var sweep=[(Int,Int,UUID)]()
        for t in p.tracks where !t.isHidden && t.kind == .video {
            for c in t.clips where c.isEnabled && c.range.overlaps(r) {
                let a=max(c.start,r.lowerBound),b=min(c.end,r.upperBound)
                if c.isPlaceholder { add(.init(.empty,a,b,"素材を入れていない枠です。")) }
                if c.duration<=2 && !c.isCaption && !c.isPlaceholder && c.mediaID != nil { add(.init(.flashCut,a,b,"\(c.duration) コマの素材です。")) }
                guard c.isCaption,let title=c.title else { continue }
                let text=title.texts.joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
                let lines=text.components(separatedBy:"\n")
                let length=text.filter { !$0.isWhitespace }.count
                let cjk=text.unicodeScalars.contains { (0x3000...0x9fff).contains($0.value) || (0xac00...0xd7af).contains($0.value) }
                let cps=Double(length)*Double(fps)/Double(max(1,b-a))
                if length == 0 { add(.init(.subtitle,a,b,"字幕が空です。")) }
                if lines.count>2 || lines.contains(where:{ $0.count > (cjk ? 24 : 46) }) {
                    add(.init(.subtitle,a,b,"改行や長さを確認してください。\(lines.count) 行 / \(length) 文字"))
                }
                if cps>(cjk ? 10 : 22) || b-a<fps/3 {
                    add(.init(.subtitle,a,b,String(format:"%.1f 文字/秒。表示が短い可能性があります。",cps)))
                }
                sweep.append((a,b,t.id))
            }
        }
        var furthest=0
        for (a,b,_) in sweep.sorted(by:{$0.0<$1.0}) {
            if a<furthest { add(.init(.overlap,a,min(b,furthest),"複数の字幕が同時に表示されます。")) }
            furthest=max(b,furthest)
        }
    }

    public static func run(_ project:Project,settings:ExportSettings = .init(),options:Options = .init(),
                           progress:@escaping @Sendable(Double)->Void = { _ in }) async throws -> Self {
        let p=project.renderTimeline,opts=options
        let span=(settings.range ?? 0..<p.duration).clamped(to:0..<p.duration)
        guard !span.isEmpty else { throw ExportError.empty }
        guard [opts.blackSeconds,opts.freezeSeconds,opts.silenceSeconds].allSatisfy({ (0...3600).contains($0) }),
              (-120...0).contains(opts.silenceDB) else { throw StudioError("検査のしきい値を確認してください。") }
        var result=Self(title:p.name,fps:p.fps,offset:p.settings.timecodeOffset ?? 0,frames:span,options:options)
        if opts.text { result.examine(p) }
        var check=settings
        check.signal = .standard;check.transparent=false
        check.format = opts.picture ? (opts.sound ? .h264 : .gif) : .audio
        let test=ExportInspection(p,check,allowSilence:true)
        if let issue=test.issue,opts.picture || opts.sound {
            result.add(.init(.missing,span.lowerBound,span.upperBound,issue))
            result.sort();progress(1);return result
        }
        let audio=opts.sound && test.hasAudio
        let share=opts.picture ? (audio ? 0.72 : 1) : 0.0
        if opts.picture {
            if !opts.fullResolution { check.shortSide=min(288,Int(check.size(for:p.settings).height),Int(check.size(for:p.settings).width)) }
            let source=try await FrameStream.prepare(p,check,master:.init())
            result.pictureWidth=Int(source.size.width);result.pictureHeight=Int(source.size.height)
            let copy=result
            result=try await MediaWork.perform { flag in
                var analysis=PictureMeter(copy)
                try source.scan(flag,progress:{ progress(share*$0) }) { image,frame in
                    analysis.next(image,frame)
                }
                return analysis.close()
            }
        }
        if audio {
            let range=try await AudioDelivery.prepare(p,span)
            let copy=result
            result=try await MediaWork.perform { flag in
                var meter=SoundMeter(report:copy)
                try AudioDelivery.stream(CompositionBuilder.build(p),range:range,flag:flag,progress:{ progress(share+(1-share)*$0) }) { samples in
                    meter.feed(samples)
                }
                return meter.close()
            }
        }
        result.sort();progress(1);return result
    }
}

private struct PictureMeter {
    var report:QualityAudit
    private let w=96,h=54
    private var rgba=[UInt8](repeating:0,count:96*54*4)
    private var previous=[UInt8](repeating:0,count:96*54)
    private var priorMean=0.0
    private var priorDelta=0.0
    private var black:Int?,white:Int?,frozen:Int?
    init(_ report:QualityAudit) { self.report=report }
    mutating func next(_ image:CIImage,_ frame:Int) {
        let extent=image.extent
        let tiny=image.transformed(by:CGAffineTransform(scaleX:Double(w)/extent.width,y:Double(h)/extent.height),highQualityDownsample:true)
        FrameRenderer.shared.context.render(tiny,toBitmap:&rgba,rowBytes:w*4,bounds:CGRect(x:0,y:0,width:w,height:h),format:.RGBA8,colorSpace:ColorSpaces.srgb)
        var sum=0,jump=0,dark=0,light=0
        for i in 0..<(w*h) {
            let y=(54*Int(rgba[4*i])+183*Int(rgba[4*i+1])+19*Int(rgba[4*i+2]))>>8
            sum+=y;jump+=abs(y-Int(previous[i]));previous[i]=UInt8(y)
            if y<13 { dark+=1 }
            if y>245 { light+=1 }
        }
        let mean=Double(sum)/Double(w*h),delta=mean-priorMean,isBlack=dark*100>w*h*98,isWhite=light*100>w*h*98
        if report.pictureFrames>1 && abs(priorDelta)>95 && abs(delta)>95 && priorDelta*delta<0 {
            report.add(.init(.jump,frame-1,frame,"1 コマで明るさが大きく戻ります。"))
        }
        if isBlack { if black == nil { black=frame } }
        else if let from=black { end(.black,from,frame);black=nil }
        if isWhite { if white == nil { white=frame } }
        else if let from=white { end(.white,from,frame);white=nil }
        if !isBlack && !isWhite && report.pictureFrames>0 && Double(jump)/Double(w*h)<0.27 {
            if frozen == nil { frozen=frame-1 }
        } else if let from=frozen { end(.staticFrame,from,frame);frozen=nil }
        priorMean=mean;priorDelta=delta;report.pictureFrames+=1
    }
    private mutating func end(_ kind:QualityAudit.Finding.Kind,_ a:Int,_ b:Int) {
        let seconds=Double(b-a)/Double(report.fps)
        let limit=kind == .staticFrame ? report.options.freezeSeconds : report.options.blackSeconds
        if seconds>=limit { report.add(.init(kind,a,b,String(format:"%.2f 秒間、%@が続きます。",seconds,kind.rawValue))) }
    }
    mutating func close() -> QualityAudit {
        let frame=report.frames.upperBound
        if let a=black { end(.black,a,frame) }
        if let a=white { end(.white,a,frame) }
        if let a=frozen { end(.staticFrame,a,frame) }
        return report
    }
}

struct SoundMeter {
    var report:QualityAudit
    private var level=LoudnessMeter()
    private var tp=TruePeakMeter()
    private var silent:Int?,over:Int?,phase:Int?
    private var cursor=0
    private var left=0.0,right=0.0,lr=0.0
    private var blockPeak:Float=0
    private let gate:Float
    init(report:QualityAudit) {
        self.report=report;gate=Float(pow(10,report.options.silenceDB/20))
    }
    mutating func feed(_ samples:UnsafeBufferPointer<Float>) {
        level.add(samples);tp.add(samples)
        var i=0
        while i+1<samples.count {
            let l=samples[i],r=samples[i+1]
            let peak=max(abs(l),abs(r))
            let t=report.soundSamples
            if peak<gate {
                if silent == nil { silent=t }
            } else if let a=silent { end(.silence,a,t);silent=nil }
            if peak>=1 {
                if over == nil { over=t }
            } else if let a=over { end(.clipping,a,t);over=nil }
            left+=Double(l*l);right+=Double(r*r);lr+=Double(l*r)
            blockPeak=max(blockPeak,peak)
            cursor+=1
            report.soundSamples+=1
            if cursor==4800 {
                if blockPeak>0.01 && lr < -0.94*sqrt(left*right) {
                    if phase == nil { phase=t+1-cursor }
                } else if let a=phase { end(.phase,a,t+1-cursor);phase=nil }
                cursor=0;left=0;right=0;lr=0;blockPeak=0
            }
            i+=2
        }
    }
    private mutating func end(_ kind:QualityAudit.Finding.Kind,_ start:Int,_ end:Int) {
        let seconds=Double(end-start)/48000
        let first=report.frames.lowerBound+report.fps.frame(atSample:start)
        let last=min(report.frames.upperBound,report.frames.lowerBound+report.fps.frames(coveringSamples:end))
        switch kind {
        case .silence:
            if seconds>=report.options.silenceSeconds { report.add(.init(.silence,first,last,String(format:"%.2f 秒、左右とも %.1f dBFS 未満です。",seconds,report.options.silenceDB))) }
        case .clipping:
            if end-start>=3 {
                if let prior=report.findings.last,prior.kind == .clipping && first<=prior.last {
                    report.findings[report.findings.count-1].last=max(prior.last,last)
                } else { report.add(.init(.clipping,first,last,"フルスケール以上の値が 3 サンプル以上連続しています。")) }
            }
        case .phase:
            if seconds>=0.3 { report.add(.init(.phase,first,last,"左右で強い負の相関があります。モノラルで確認してください。")) }
        default:break
        }
    }
    mutating func close() -> QualityAudit {
        let span=report.frames
        if let a=silent { end(.silence,a,report.soundSamples) }
        if let a=over { end(.clipping,a,report.soundSamples) }
        if let a=phase { end(.phase,a,report.soundSamples) }
        let volume=level.integrated,goal=report.options.target
        report.truePeak=tp.finish()
        report.lufs=volume > -70 ? volume : nil
        report.dynamicRange=level.rangeLU;report.shortTerm=level.maxShortTerm
        if let l=report.lufs,abs(l-goal.lufs)>1 {
            report.add(.init(.level,span.lowerBound,span.upperBound,String(format:"全体 %.1f LUFS。目標 %.1f LUFS と 1 LU 以上離れています。",l,goal.lufs)))
        }
        if let peak=report.truePeak,peak>goal.ceiling {
            report.add(.init(.peak,span.lowerBound,span.upperBound,String(format:"最大 %.2f dBTP。設定した上限 %.1f dBTP を超えています。",peak,goal.ceiling)))
        }
        return report
    }
}

extension OutputRecipe {
    func inspection(_ p:Project,at folder:URL,progress:@escaping @Sendable(Double)->Void) async throws {
        var options=QualityAudit.Options()
        options.picture = !format.sound;options.sound = format != .gif && (format != .images || series.audio)
        options.text = !format.sound
        options.target=settings.loudnessTarget ?? LoudnessTarget()
        let report=try await QualityAudit.run(p,settings:native,options:options,progress:progress)
        try report.json.write(to:folder.appendingPathComponent("QC-timeline.json"),options:.withoutOverwriting)
        try report.csv.write(to:folder.appendingPathComponent("QC-timeline.csv"),options:.withoutOverwriting)
    }
}
