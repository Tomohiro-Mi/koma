import AVFoundation
import Foundation
import KomaCore

/// 7.1.2 のベッドと動く音（オブジェクト）を 1 つの ADM BWF に書く。
/// 構造は ITU-R BS.2076 と Dolby Atmos Master ADM Profile の部屋座標にそろえる。
public enum SpatialMaster {
    public struct Report:Sendable { public let channels:Int,objects:Int,frames:Int,clipped:Int;public let peak:Double? }
    static let bed:[(name:String,x:Double,y:Double,z:Double)] = [
        ("L",-1,1,0),("R",1,1,0),("C",0,1,0),("LFE",-1,1,-1),("Lss",-1,0,0),("Rss",1,0,0),("Lrs",-1,-1,0),("Rrs",1,-1,0),("Lts",-1,0,1),("Rts",1,0,1)]
    /// 位置を更新する間隔。20 ミリ秒はどの時刻も小数 5 桁で表せる。
    static let step = 960

    static func time(_ sample:Int) -> String {
        let s = sample/48000,f = sample%48000*25/12
        return String(format:"%02d:%02d:%02d.%05d",s/3600,s/60%60,s%60,f)
    }
    private static func escape(_ s:String) -> String {
        s.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
    }
    private static func number(_ v:Double) -> String { String(format:"%.6f",v == 0 ? 0 : v) }
    struct Voice { let name:String,object:SpatialObject,side:Double }

    /// 1 本のオブジェクトの位置の並び。変わったところだけを区間にする。
    static func blocks(_ v:Voice,start:Int,frames:Int,fps:FrameRate) -> [(at:Int,count:Int,p:SpatialPoint)] {
        func place(_ sample:Int) -> SpatialPoint {
            var p = v.object.position(at:Double(sample)*fps.value/48000+Double(start))
            p.x = (((p.x+v.side*v.object.width).clamped(to:-1...1))*200).rounded()/200
            p.y = (p.y*200).rounded()/200;p.z = (p.z*200).rounded()/200;p.frame = 0
            return p
        }
        if v.object.points.count == 1 { return [(0,frames,place(0))] }
        var out = [(at:Int,count:Int,p:SpatialPoint)]()
        for at in stride(from:0,to:frames,by:step) {
            let p = place(at),n = min(step,frames-at)
            if let last = out.last,last.p == p { out[out.count-1].count += n } else { out.append((at,n,p)) }
        }
        return out
    }
    static func document(title:String,voices:[Voice],start:Int,frames:Int,fps:FrameRate) -> (xml:Data,chna:Data) {
        var x = "",tracks = [(uid:String,track:String,pack:String)]()
        let end = time(frames)
        x += "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ebuCoreMain xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns=\"urn:ebu:metadata-schema:ebuCore_2016\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xml:lang=\"en\"><coreMetadata><format><audioFormatExtended version=\"ITU-R_BS.2076-2\">\n"
        x += "<audioProgramme audioProgrammeID=\"APR_1001\" audioProgrammeName=\"\(escape(title))\" start=\"\(time(0))\" end=\"\(end)\"><audioContentIDRef>ACO_1001</audioContentIDRef>"
        for i in voices.indices { x += "<audioContentIDRef>ACO_\(hex(0x1002+i))</audioContentIDRef>" }
        x += "</audioProgramme>\n"
        func content(_ id:Int,_ name:String,_ dialogue:Int) {
            x += "<audioContent audioContentID=\"ACO_\(hex(id))\" audioContentName=\"\(escape(name))\"><audioObjectIDRef>AO_\(hex(id))</audioObjectIDRef><dialogue \(dialogue == 2 ? "mixedContentKind" : "nonDialogueContentKind")=\"0\">\(dialogue)</dialogue></audioContent>\n"
        }
        content(0x1001,"Bed",2)
        for (i,v) in voices.enumerated() { content(0x1002+i,v.name,2) }
        func uid(_ i:Int) -> String { "ATU_"+String(format:"%08X",i+1) }
        x += "<audioObject audioObjectID=\"AO_1001\" audioObjectName=\"Bed\" start=\"\(time(0))\" duration=\"\(end)\"><audioPackFormatIDRef>AP_00011001</audioPackFormatIDRef>"
        for i in bed.indices { x += "<audioTrackUIDRef>\(uid(i))</audioTrackUIDRef>" }
        x += "</audioObject>\n"
        for (i,v) in voices.enumerated() {
            x += "<audioObject audioObjectID=\"AO_\(hex(0x1002+i))\" audioObjectName=\"\(escape(v.name))\" start=\"\(time(0))\" duration=\"\(end)\"><audioPackFormatIDRef>AP_0003\(hex(0x100b+i))</audioPackFormatIDRef><audioTrackUIDRef>\(uid(bed.count+i))</audioTrackUIDRef></audioObject>\n"
        }
        x += "<audioPackFormat audioPackFormatID=\"AP_00011001\" audioPackFormatName=\"Bed\" typeLabel=\"0001\" typeDefinition=\"DirectSpeakers\">"
        for i in bed.indices { x += "<audioChannelFormatIDRef>AC_0001\(hex(0x1001+i))</audioChannelFormatIDRef>" }
        x += "</audioPackFormat>\n"
        for (i,v) in voices.enumerated() {
            x += "<audioPackFormat audioPackFormatID=\"AP_0003\(hex(0x100b+i))\" audioPackFormatName=\"\(escape(v.name))\" typeLabel=\"0003\" typeDefinition=\"Objects\"><audioChannelFormatIDRef>AC_0003\(hex(0x100b+i))</audioChannelFormatIDRef></audioPackFormat>\n"
        }
        func signal(_ kind:String,_ id:Int,_ name:String,_ pack:String,_ index:Int) {
            let k = kind+hex(id)
            x += "<audioStreamFormat audioStreamFormatID=\"AS_\(k)\" audioStreamFormatName=\"PCM_\(escape(name))\" formatLabel=\"0001\" formatDefinition=\"PCM\"><audioChannelFormatIDRef>AC_\(k)</audioChannelFormatIDRef><audioTrackFormatIDRef>AT_\(k)_01</audioTrackFormatIDRef></audioStreamFormat>\n"
            x += "<audioTrackFormat audioTrackFormatID=\"AT_\(k)_01\" audioTrackFormatName=\"PCM_\(escape(name))\" formatLabel=\"0001\" formatDefinition=\"PCM\"><audioStreamFormatIDRef>AS_\(k)</audioStreamFormatIDRef></audioTrackFormat>\n"
            x += "<audioTrackUID UID=\"\(uid(index))\" sampleRate=\"48000\" bitDepth=\"24\"><audioTrackFormatIDRef>AT_\(k)_01</audioTrackFormatIDRef><audioPackFormatIDRef>\(pack)</audioPackFormatIDRef></audioTrackUID>\n"
            tracks.append((uid(index),"AT_\(k)_01",pack))
        }
        for (i,b) in bed.enumerated() {
            let k = hex(0x1001+i)
            x += "<audioChannelFormat audioChannelFormatID=\"AC_0001\(k)\" audioChannelFormatName=\"RoomCentric\(b.name)\" typeLabel=\"0001\" typeDefinition=\"DirectSpeakers\">"
            if b.name == "LFE" { x += "<frequency typeDefinition=\"lowPass\">120</frequency>" }
            x += "<audioBlockFormat audioBlockFormatID=\"AB_0001\(k)_00000001\"><speakerLabel>RC_\(b.name)</speakerLabel><cartesian>1</cartesian>"
            x += "<position coordinate=\"X\">\(number(b.x))</position><position coordinate=\"Y\">\(number(b.y))</position><position coordinate=\"Z\">\(number(b.z))</position></audioBlockFormat></audioChannelFormat>\n"
            signal("0001",0x1001+i,"RoomCentric"+b.name,"AP_00011001",i)
        }
        for (i,v) in voices.enumerated() {
            let k = hex(0x100b+i)
            x += "<audioChannelFormat audioChannelFormatID=\"AC_0003\(k)\" audioChannelFormatName=\"\(escape(v.name))\" typeLabel=\"0003\" typeDefinition=\"Objects\">"
            for (n,b) in blocks(v,start:start,frames:frames,fps:fps).enumerated() {
                let until = b.at+b.count
                // 丸めたあとの終わりと次の始まりを必ず一致させる
                let ticks = until*25/12-b.at*25/12
                let d = String(format:"%02d:%02d:%02d.%05d",ticks/360_000_000,ticks/6_000_000%60,ticks/100_000%60,ticks%100_000)
                x += "<audioBlockFormat audioBlockFormatID=\"AB_0003\(k)_\(String(format:"%08x",n+1))\" rtime=\"\(time(b.at))\" duration=\"\(d)\"><cartesian>1</cartesian>"
                x += "<position coordinate=\"X\">\(number(b.p.x))</position><position coordinate=\"Y\">\(number(b.p.y))</position><position coordinate=\"Z\">\(number(b.p.z))</position>"
                if v.object.size > 0 { let s = number(v.object.size);x += "<width>\(s)</width><depth>\(s)</depth><height>\(s)</height>" }
                x += "<jumpPosition interpolationLength=\"\(n == 0 ? "0" : "0.005208")\">1</jumpPosition></audioBlockFormat>"
            }
            x += "</audioChannelFormat>\n"
            signal("0003",0x100b+i,v.name,"AP_0003"+k,bed.count+i)
        }
        x += "</audioFormatExtended></format></coreMetadata></ebuCoreMain>\n"
        var c = Data()
        c.little(UInt16(tracks.count));c.little(UInt16(tracks.count))
        for (i,t) in tracks.enumerated() {
            c.little(UInt16(i+1));c.ascii(t.uid,12);c.ascii(t.track,14);c.ascii(t.pack,11);c.append(0)
        }
        return (Data(x.utf8),c)
    }
    private static func hex(_ n:Int) -> String { String(format:"%04x",n) }

    /// 部屋の 7.1.4 に並ぶスピーカーへの割り当て。左右・前後・高さを等パワーで分ける。
    static func room(_ p:SpatialPoint) -> [Double] {
        func fade(_ v:Double) -> (Double,Double) { let a = v.clamped(to:0...1)*Double.pi/2;return (cos(a),sin(a)) }
        var g = [Double](repeating:0,count:12) // L R C LFE Lss Rss Lrs Rrs Ltf Rtf Ltr Rtr
        let (low,high) = fade(p.z),(left,right) = fade((p.x+1)/2)
        let row = p.y >= 0 ? fade(1-p.y) : fade(-p.y)
        let front = p.y >= 0 ? row.0 : 0,side = p.y >= 0 ? row.1 : row.0,rear = p.y >= 0 ? 0 : row.1
        // 前列は L–C–R の 3 点で分ける
        let f = p.x < 0 ? fade(p.x+1) : fade(p.x)
        if p.x < 0 { g[0] = f.0*front*low;g[2] = f.1*front*low } else { g[2] = f.0*front*low;g[1] = f.1*front*low }
        g[4] = left*side*low;g[5] = right*side*low;g[6] = left*rear*low;g[7] = right*rear*low
        let (tr,tf) = fade((p.y+1)/2)
        g[8] = left*tf*high;g[9] = right*tf*high;g[10] = left*tr*high;g[11] = right*tr*high
        return g
    }

    private struct Source { let role:AudioRole?,object:Int?,parent:AudioRole }

    /// `room` を指定すると、試聴用に 7.1.4 へまとめた CAF を書く。
    @discardableResult public static func write(_ project:Project,to url:URL,range:Range<Int>? = nil,room audition:Bool = false,replace:Bool = false,
                                                progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> Report {
        let p = project.renderTimeline,mix = project.spatial ?? SpatialMix()
        guard mix.isValid else { throw StudioError("立体音響の配置を確認してください。") }
        guard url.pathExtension.lowercased() == (audition ? "caf" : "wav") else { throw StudioError("保存先の拡張子を確認してください。") }
        guard replace || !FileManager.default.fileExists(atPath:url.path) else { throw CocoaError(.fileWriteFileExists) }
        guard !p.media.contains(where:{ $0.url.standardizedFileURL == url.standardizedFileURL }) else { throw StudioError("元の音声は上書きできません。") }
        let r = try await AudioDelivery.prepare(p,range),frames = AudioDelivery.samples(r.duration),roles = p.soundingRoles
        let first = (range ?? 0..<p.duration).clamped(to:0..<p.duration).lowerBound
        // 複合クリップの中だけにある音や、消えた音は対象にしない
        let objects = mix.objects.filter { o in o.role.map(roles.contains) ?? (o.clip.flatMap { p.clip($0) }.map { roles.contains($0.audio.role) } ?? false) }
        let voices = objects.flatMap { o in [Voice(name:o.name+" L",object:o,side:-1),Voice(name:o.name+" R",object:o,side:1)] }
        guard voices.count <= 118 else { throw StudioError("オブジェクトは合わせて 118 本までです。") }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".koma-\(UUID()).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at:temp) }
        let report = try await MediaWork.perform { flag -> Report in
            let stems = try roles.map { try MixCursor(CompositionBuilder.build(p,stem:$0),range:r,send:p.mix.send($0)) }
            let solos = try objects.map { o -> MixCursor? in
                guard let c = o.clip,let role = p.clip(c)?.audio.role else { return nil }
                return try MixCursor(CompositionBuilder.build(p,stem:role,onlySound:c),range:r,send:.init())
            }
            let width = audition ? 12 : bed.count+voices.count
            var file:FileHandle?,caf:AVAudioFile?,format:AVAudioFormat?
            if audition {
                guard let layout = AVAudioChannelLayout(layoutTag:kAudioChannelLayoutTag_Atmos_7_1_4) else { throw StudioError("7.1.4 の試聴に対応していません。") }
                let f = AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:48000,interleaved:true,channelLayout:layout)
                caf = try AVAudioFile(forWriting:temp,settings:f.settings,commonFormat:.pcmFormatFloat32,interleaved:true);format = f
            } else {
                let made = document(title:p.name,voices:voices,start:first,frames:frames,fps:p.fps)
                guard made.xml.count < 1_000_000_000 else { throw StudioError("動きの記録が大きすぎます。キーを減らしてください。") }
                let names = bed.map(\.name)+voices.map { $0.name.replacingOccurrences(of:"&",with:"+").replacingOccurrences(of:"<",with:"(").replacingOccurrences(of:">",with:")") }
                let tc = (p.settings.timecodeOffset ?? 0)+first
                try WaveHeader.make(names:names,mask:0,bits:24,frames:frames,origin:MixPoint.sample(frame:tc,fps:p.fps),description:"Koma ADM 7.1.2 + \(voices.count) objects",
                                    spatial:[("axml",made.xml),("chna",made.chna)]).write(to:temp,options:.withoutOverwriting)
                file = try FileHandle(forWritingTo:temp);_ = try file?.seekToEnd()
            }
            defer { try? file?.close() }
            let block = 3840
            var a = [Float](repeating:0,count:block*2),b = a,out = [Double](repeating:0,count:block*width),bytes = Data(count:block*width*3)
            var rest = [[Double]](repeating:[Double](repeating:0,count:block*2),count:objects.count),high = 0.0,over = 0,mark = -1
            for at in stride(from:0,to:frames,by:block) {
                try flag.check()
                let n = min(block,frames-at)
                for i in 0..<n*width { out[i] = 0 }
                for i in rest.indices { for k in 0..<2*n { rest[i][k] = 0 } }
                for (ri,role) in roles.enumerated() {
                    guard let stem = stems[ri] else { continue }
                    try stem.read(at,n,into:&a)
                    // クリップのオブジェクトは役割の合計から引く。足し戻すと必ず元のミックスになる。
                    for (oi,o) in objects.enumerated() where o.clip != nil && p.clip(o.clip!)?.audio.role == role {
                        guard let solo = solos[oi] else { continue }
                        try solo.read(at,n,into:&b)
                        for k in 0..<2*n { rest[oi][k] += Double(b[k]);a[k] -= b[k] }
                    }
                    if let oi = objects.firstIndex(where:{ $0.role == role }) {
                        for k in 0..<2*n { rest[oi][k] += Double(a[k]) }
                        continue
                    }
                    let s = stem.send
                    for i in 0..<n {
                        let k = i*width,l = Double(a[2*i]),rr = Double(a[2*i+1]),c = (l+rr)*0.5
                        out[k] += l*s.front;out[k+1] += rr*s.front;out[k+2] += c*s.center
                        if s.lfe > 0 { out[k+3] += s.lfe*stem.low2.run(stem.low1.run(c)) }
                        out[k+4] += l*s.side;out[k+5] += rr*s.side;out[k+6] += l*s.rear;out[k+7] += rr*s.rear
                        if let h = s.height,h > 0 {
                            if audition { let q = h*0.7071;out[k+8] += l*q;out[k+9] += rr*q;out[k+10] += l*q;out[k+11] += rr*q }
                            else { out[k+8] += l*h;out[k+9] += rr*h }
                        }
                    }
                }
                for oi in objects.indices {
                    if audition {
                        for (c,side) in [-1.0,1].enumerated() {
                            for start in stride(from:0,to:n,by:480) {
                                var pos = objects[oi].position(at:Double(at+start)*p.fps.value/48000+Double(first))
                                pos.x = (pos.x+side*objects[oi].width).clamped(to:-1...1)
                                let g = room(pos)
                                for i in start..<min(n,start+480) { let v = rest[oi][2*i+c];for ch in 0..<12 where g[ch] != 0 { out[i*width+ch] += v*g[ch] } }
                            }
                        }
                    } else {
                        for i in 0..<n { let k = i*width+bed.count+2*oi;out[k] = rest[oi][2*i];out[k+1] = rest[oi][2*i+1] }
                    }
                }
                if let caf,let format {
                    guard let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n)),let d = buffer.floatChannelData?[0] else { throw StudioError("試聴用のメモリが足りません。") }
                    buffer.frameLength = AVAudioFrameCount(n)
                    for i in 0..<n*width { d[i] = Float(out[i].clamped(to:-1...1));high = max(high,abs(out[i])) }
                    try caf.write(from:buffer)
                } else {
                    bytes.withUnsafeMutableBytes { raw in
                        let buf = raw.bindMemory(to:UInt8.self)
                        for i in 0..<n*width {
                            let v = out[i].isFinite ? out[i] : 0
                            high = max(high,abs(v));if abs(v) > 1 { over += 1 }
                            let q = Int((v*8_388_608).rounded().clamped(to:-8_388_608...8_388_607))
                            buf[3*i] = UInt8(truncatingIfNeeded:q);buf[3*i+1] = UInt8(truncatingIfNeeded:q >> 8);buf[3*i+2] = UInt8(truncatingIfNeeded:q >> 16)
                        }
                    }
                    try file?.write(contentsOf:bytes.prefix(n*width*3))
                }
                let now = (at+n)*200/frames;if now != mark { mark = now;progress(Double(now)/200) }
            }
            if let file {
                if !(frames*width*3).isMultiple(of:2) { try file.write(contentsOf:Data([0])) }
                try file.synchronize()
            }
            caf?.close()
            return Report(channels:width,objects:objects.count,frames:frames,clipped:over,peak:high > 0 ? 20*log10(high) : nil)
        }
        try Task.checkCancellation()
        if replace && FileManager.default.fileExists(atPath:url.path) { _ = try FileManager.default.replaceItemAt(url,withItemAt:temp) }
        else { try FileManager.default.moveItem(at:temp,to:url) }
        return report
    }
}
