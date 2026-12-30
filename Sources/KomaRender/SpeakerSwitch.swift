import AVFoundation
import KomaCore

/// Suggest angles from isolated dialogue feeds. Never moves the sync points or
/// replaces the editor's choice of program audio. Analysis uses 50 ms RMS windows.
public enum SpeakerSwitch {
    public enum Side:String, CaseIterable, Identifiable, Sendable {
        case all = "左右", left = "左", right = "右"
        public var id:String { rawValue }
    }
    public struct Feed:Equatable,Sendable {
        public var audio:Int
        public var side:Side = .all
        public var stream = 0
        public var trim = 0.0
        public init(_ source:Int,side:Side = .all) { audio = source; self.side = side }
    }
    public struct Options: Sendable {
        public var inputs = [Int:Feed]()
        public var wide:Int?
        public var hold = 1.5
        public var lead = 0.16
        public var threshold = -50.0
        public var advantage = 4.5
        public var silence = 1.6
        public init(_ cam:Multicam) {
            for i in cam.cameras.indices where cam.cameras[i].hasAudio { inputs[i] = Feed(i) }
        }
    }
    static let hz = 20
    public static func propose(_ session:Multicam,options o:Options,progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> Multicam {
        let fps = session.fps, duration = session.duration
        let list = o.inputs.keys.filter { $0 != o.wide }.sorted()
        guard duration > 0, list.count >= 2, (duration/fps) <= 12*3600,
              o.wide.map(session.cameras.indices.contains) != false,
              (0.4...30).contains(o.hold),(-1...1).contains(o.lead),(-96...0).contains(o.threshold),
              (1...24).contains(o.advantage),(0.3...10).contains(o.silence) else {
            throw StudioError("2 台以上にマイクを指定してください。共通の映像を 12 時間まで解析できます。")
        }
        let count = Int((Double(duration*hz)/Double(fps)-1e-6).rounded(.up))
        var meters = [Int:[Float]]()
        for (j,camera) in list.enumerated() {
            try Task.checkCancellation()
            guard session.cameras.indices.contains(camera),let f = o.inputs[camera],session.cameras.indices.contains(f.audio),
                  (-30...30).contains(f.trim),let e = await AssetStore.shared.load(session.cameras[f.audio].path),
                  e.streams.indices.contains(f.stream) else { throw StudioError("カメラ \(camera+1) のマイクに指定した音声がありません。") }
            let start = session.sourceFrame(f.audio,at:0)
            let range = CMTimeRange(start:fps.time(start),
                                    duration:fps.time(duration))
            meters[camera] = try await MediaWork.perform { flag in
                try measure(entry:e,range:range,feed:f,count:count,flag:flag)
            }
            progress(Double(j+1)/Double(list.count)*0.94)
        }
        let samples = meters
        let result = try await MediaWork.perform { flag in
            try route(session,options:o,meters:samples,flag:flag)
        }
        progress(1)
        return result
    }
    static func measure(entry:AssetStore.Entry,range:CMTimeRange,feed:Feed,count:Int,flag:MediaWork.Cancellation) throws -> [Float] {
        let reader = try AVAssetReader(asset:entry.asset)
        reader.timeRange = range
        let rate = 8000, hop = rate/hz
        let output = AVAssetReaderTrackOutput(track:entry.streams[feed.stream],outputSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:rate, AVNumberOfChannelsKey:2,
            AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:false,AVLinearPCMIsNonInterleaved:false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw StudioError("入力音声の解析に対応していません。") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var rms = [Float](repeating:0,count:count)
        // Remove DC and subsonic handling noise before measuring the two sides.
        var previous = SIMD2<Float>.zero, y = previous
        while let b = output.copyNextSampleBuffer() {
            try flag.check()
            guard let data = b.dataBuffer, b.presentationTimeStamp.isNumeric else { throw StudioError("音声位置を確認できません。") }
            let pos = Int(((b.presentationTimeStamp.seconds-range.start.seconds)*Double(rate)).rounded())
            try data.withUnsafeMutableBytes { raw in
                let pcm = raw.bindMemory(to:Float.self)
                for i in 0..<(pcm.count/2) {
                    let k = pos+i
                    guard k >= 0 && k/hop < count else { continue }
                    let next = SIMD2(pcm[i*2],pcm[i*2+1])
                    y = (y+next-previous)*0.92;previous = next
                    let square = y*y, level:Float
                    switch feed.side {
                    case .all: level = (square.x+square.y)*0.5
                    case .left: level = square.x
                    case .right: level = square.y
                    }
                    if level.isFinite { rms[k/hop] += level }
                }
            }
        }
        guard reader.status != .failed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        // Smooth the short valleys inside words without responding to isolated clicks.
        let db = rms.map { 10*log10(max(0.0000000001,$0/Float(hop))) + Float(feed.trim) }
        return db.indices.map { i in
            let a = db[max(0,i-1)],b = db[i],c = db[min(db.count-1,i+1)]
            return max(min(a,b),min(max(a,b),c))
        }
    }
    static func route(_ session:Multicam,options o:Options,meters:[Int:[Float]],flag:MediaWork.Cancellation) throws -> Multicam {
        let feeds = meters.keys.sorted()
        guard let count = meters.values.first?.count, count > 0, meters.values.allSatisfy({$0.count == count}) else { throw StudioError("マイクの音を読み取れません。") }
        let hold = Int((o.hold*Double(session.fps)).rounded()), lead = Int((o.lead*Double(session.fps)).rounded())
        let duration = session.duration
        var pending:Int?, streak = 0, silent = 0
        var cuts = [(frame:Int,camera:Int)](), spoken = Set<Int>()
        for i in 0..<count {
            if i%1024 == 0 { try flag.check() }
            var best:Float = -150, runner:Float = -150, key = -1
            for id in feeds {
                let db = meters[id]![i]
                if db > best { runner = best; best = db; key = id }
                else { runner = max(db,runner) }
            }
            let target:Int?
            if best < Float(o.threshold) {
                silent += 1
                target = silent >= Int(o.silence*Double(hz)) ? o.wide : nil
            } else {
                silent = 0
                if best-runner >= Float(o.advantage) { target = key }
                else { target = o.wide != nil && runner > Float(o.threshold) ? o.wide : nil }
            }
            if target != pending { pending = target; streak = 0 }
            streak += 1
            guard let c = target, streak >= (c == o.wide ? 8 : 5) else { continue }
            if c != o.wide { spoken.insert(c) }
            guard cuts.last?.camera != c else { continue }
            let earliest = (cuts.last?.frame ?? -hold)+hold
            let onset = Int((Double(i-streak+1)*Double(session.fps)/Double(hz)).rounded())-lead
            let at = cuts.isEmpty ? 0 : max(earliest,onset,0)
            guard at <= Int(Double(i)*Double(session.fps)/Double(hz))+max(0,-lead),at+hold <= duration else { continue }
            cuts.append((at,c))
        }
        guard !cuts.isEmpty, !spoken.isEmpty else {
            throw StudioError("優勢なマイクを特定できません。同じミックス音声を複数台で使っている場合は、話者ごとの入力を指定してください。")
        }
        var result = session
        try result.replaceCuts(cuts)
        return result
    }
}

