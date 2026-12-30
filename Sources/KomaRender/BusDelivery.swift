import Foundation
import AVFoundation
import KomaCore

public struct LoudnessPoint:Sendable {
    public let seconds:Double
    public let momentary,shortTerm:Double?
}

public struct BusReport:Sendable {
    public let history:[LoudnessPoint]
    public let lufs,range,peak:Double?
    public let clipped:Int
    public let files:[String]
    public let frames:Int
    public var csv:Data {
        var lines = ["seconds,momentary_lufs,short_term_lufs"]
        func number(_ x:Double?)->String { x.map { String(format:"%.3f",locale:Locale(identifier:"en_US_POSIX"),$0) } ?? "" }
        for row in history { lines.append([number(row.seconds),number(row.momentary),number(row.shortTerm)].joined(separator:",")) }
        return Data((lines.joined(separator:"\r\n")+"\r\n").utf8)
    }
}

private final class WaveSink {
    let output:FileHandle
    let name:String
    var clipped = 0
    init(_ directory:URL,name:String,frames:Int,origin:Int) throws {
        self.name = name
        let file = directory.appendingPathComponent(name)
        let header = try WaveHeader.make(names:["L","R"],mask:3,bits:24,frames:frames,origin:origin,description:"Koma stereo submix")
        try header.write(to:file,options:.withoutOverwriting)
        output = try FileHandle(forWritingTo:file)
        try output.seekToEnd()
    }
    func append(_ samples:[Float],count:Int) throws {
        var bytes = Data(count:count*6)
        bytes.withUnsafeMutableBytes { buffer in
            let x = buffer.bindMemory(to:UInt8.self)
            for i in 0..<(2*count) {
                let v = samples[i].isFinite ? samples[i]:0
                if abs(v)>1 { clipped += 1 }
                let n = Int((Double(v)*8388608).rounded().clamped(to:-8388608...8388607))
                x[i*3] = UInt8(truncatingIfNeeded:n)
                x[i*3+1] = UInt8(truncatingIfNeeded:n>>8)
                x[i*3+2] = UInt8(truncatingIfNeeded:n>>16)
            }
        }
        try output.write(contentsOf:bytes)
    }
}

public extension AudioDelivery {
    /// With no desk this analyzes ordinary playback. With a desk, the same
    /// block loop drives the meter, stereo master and every separate stem.
    static func submix(_ project:Project,desk:Submix? = nil,to folder:URL? = nil,range:Range<Int>? = nil,
                       progress:@escaping @Sendable(Double)->Void = { _ in }) async throws -> BusReport {
        let p = project.renderTimeline, fm = FileManager.default
        try desk?.validate()
        if let folder,fm.fileExists(atPath:folder.path) { throw CocoaError(.fileWriteFileExists) }
        let span = try await prepare(p,range)
        let total = samples(span.duration),offset = samples(span.start)
        let origin = MixPoint.sample(frame:p.settings.timecodeOffset ?? 0,fps:p.fps)+offset
        let temp = folder.map { $0.deletingLastPathComponent().appendingPathComponent(".mix-\(UUID())") }
        if let temp { try fm.createDirectory(at:temp,withIntermediateDirectories:false) }
        defer { if let temp { try? fm.removeItem(at:temp) } }
        let report = try await MediaWork.perform { flag -> BusReport in
            let buses = desk?.buses ?? [],block = 4096
            let roles = p.soundingRoles
            let inputs = try (desk == nil ? [AudioRole?.none]:roles.map(Optional.some)).map {
                try MixCursor(CompositionBuilder.build(p,stem:$0),range:span,send:.init())
            }
            let names = roles.map(\.rawValue)+buses.map(\.key)
            let connections = buses.map { b in
                names.enumerated().compactMap { i,key -> (Int,Float)? in
                    guard let gain = b.inputs[key] else { return nil }
                    return (i,Float(pow(10.0,gain/20)))
                }
            }
            let strips = buses.map(\.strip)+[desk?.master ?? ChannelStrip()]
            let engines = strips.map { s in
                let processor = ChannelProcessor(s,patch:.init(),points:[])
                processor.prepareStereo()
                return processor
            }
            var sinks = [WaveSink]()
            if let temp {
                for (i,b) in buses.enumerated() {
                    let text = String(b.name.prefix(40)).map { $0.isLetter || $0.isNumber || $0 == " " ? String($0):"_" }.joined()
                    let name = String(format:"%02d ",i+1)+text+".wav"
                    sinks.append(try WaveSink(temp,name:name,frames:total,origin:origin))
                }
                sinks.append(try WaveSink(temp,name:"Master.wav",frames:total,origin:origin))
            }
            var buffers = (0..<(inputs.count+buses.count)).map { _ in [Float](repeating:0,count:block*2) }
            var output = [Float](repeating:0,count:block*2),work = output
            var meter = LoudnessMeter(),tp = TruePeakMeter(),over = 0,last = -1
            let solo = buses.contains { $0.strip.solo }
            for pos in stride(from:0,to:total,by:block) {
                try flag.check()
                let count = min(block,total-pos)
                for i in inputs.indices { try inputs[i]?.read(pos,count,into:&buffers[i]) }
                for k in 0..<(count*2) { output[k] = desk == nil ? buffers[0][k]:0 }
                for i in buses.indices {
                    for k in 0..<(count*2) { work[k] = 0 }
                    for (src,gain) in connections[i] {
                        let buf = buffers[src]
                        for k in 0..<(count*2) { work[k] += gain*buf[k] }
                    }
                    engines[i].processStereo(&work,start:offset+pos,count:count)
                    if solo ? buses[i].strip.solo:buses[i].main {
                        for k in 0..<(count*2) { output[k] += work[k] }
                    }
                    if !sinks.isEmpty { try sinks[i].append(work,count:count) }
                    swap(&buffers[i+inputs.count],&work)
                }
                engines[buses.count].processStereo(&output,start:offset+pos,count:count)
                output.withUnsafeBufferPointer { ptr in
                    let slice = UnsafeBufferPointer(rebasing:ptr.prefix(count*2))
                    meter.add(slice);tp.add(slice)
                    for v in slice where abs(v)>1 { over += 1 }
                }
                try sinks.last?.append(output,count:count)
                let step = (pos+count)*200/total
                if step != last { progress(Double(step)/200);last = step }
            }
            for s in sinks { try s.output.synchronize();try s.output.close() }
            let lu = meter.integrated
            return BusReport(history:meter.history,lufs:lu > -70 ? lu:nil,range:meter.rangeLU,peak:tp.finish(),
                             clipped:over,files:sinks.map(\.name),frames:total)
        }
        try Task.checkCancellation()
        if let temp,let folder {
            try report.csv.write(to:temp.appendingPathComponent("Loudness.csv"))
            if let desk { try desk.archive().write(to:temp.appendingPathComponent("Routing.komamix")) }
            try fm.moveItem(at:temp,to:folder)
        }
        return report
    }
}
