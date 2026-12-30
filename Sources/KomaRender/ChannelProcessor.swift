import AVFoundation
import MediaToolbox
import KomaCore

/// 同一役割の入力ごとに持つフィルター。処理中はファイル操作、ロック、作業用配列の確保をしない。
private struct EQ {
    var low: Biquad, mid: Biquad, high: Biquad
    init(_ strip: ChannelStrip, rate: Double) {
        func center(_ hz: Double) -> Double { min(0.42, hz/rate) * 48000 }
        low = .peak(center(120), strip.bass.clamped(to: -18...18), 0.61)
        mid = .peak(center(1200), strip.middle.clamped(to: -18...18), 0.88)
        high = .peak(center(7000), strip.treble.clamped(to: -18...18), 0.6)
    }
    mutating func run(_ value: Float) -> Double { high.run(mid.run(low.run(Double(value)))) }
}

/// 多数の区間を AVMutableAudioMixInputParameters に順に登録すると、編集のたびに
/// 既存区間の探索が重くなる。連続した配列を 1 回構築し、実際に鳴る区間を走査する。
struct GainEnvelope {
    struct Ramp {
        let start: Double, end: Double, initial: Double, slope: Double
    }
    private var ramps: [Ramp] = []
    private var cursor = 0
    var isEmpty: Bool { ramps.isEmpty }
    init(_ points: [CompositionBuilder.GainPoint] = []) {
        ramps.reserveCapacity(points.count)
        for (a, b) in zip(points, points.dropFirst()) where a.clip == b.clip && b.time > a.time {
            ramps.append(Ramp(start: a.time, end: b.time, initial: a.gain, slope: (b.gain-a.gain)/(b.time-a.time)))
        }
    }
    mutating func seek(_ time: Double) {
        if cursor < ramps.count && ramps[cursor].start <= time && time < ramps[cursor].end { return }
        var lo = 0, hi = ramps.count
        while lo < hi {
            let i = (lo+hi)/2
            if ramps[i].end <= time { lo = i+1 } else { hi = i }
        }
        cursor = lo
    }
    mutating func value(_ time: Double) -> Float {
        while cursor < ramps.count, ramps[cursor].end <= time { cursor += 1 }
        guard cursor < ramps.count, time >= ramps[cursor].start else { return 0 }
        let v = ramps[cursor]
        return Float(max(0, v.initial + (time-v.start)*v.slope))
    }
}

final class ChannelProcessor {
    private let strip: ChannelStrip
    private var envelopeMap: GainEnvelope
    private let applyEQ: Bool, applyRack: Bool
    private let patch:AudioPatch
    private var ride: RideCursor
    private var rack: RackProcessor
    private var left: EQ, right: EQ
    private let threshold: Double, factor: Double, pan: Double
    private var attack = 0.0, release = 0.0, envelope = 0.0, rate = 48000.0
    private var enabled = false, stereo = true, planar = true

    init(_ s: ChannelStrip, patch:AudioPatch, points: [CompositionBuilder.GainPoint]) {
        strip = s; applyEQ = s.hasProcessing; envelopeMap = GainEnvelope(points)
        left = EQ(s, rate: 48000); right = left
        self.patch = patch
        applyRack = !s.bypass && s.rack.active
        ride = RideCursor(s); rack = RackProcessor(s,rate:48000)
        pan = s.balance
        threshold = pow(10, s.threshold.clamped(to: -60...0)/20)
        factor = 1 / s.ratio.clamped(to: 1...20) - 1
    }
    func reset() {
        left = EQ(strip, rate: rate); right = left; envelope = 0; rack.reset()
    }
    func prepare(_ f: AudioStreamBasicDescription) {
        enabled = f.mFormatID == kAudioFormatLinearPCM && f.mBitsPerChannel == 32 &&
            f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mSampleRate > 0 && (1...2).contains(f.mChannelsPerFrame)
        guard enabled else { return }
        stereo = f.mChannelsPerFrame == 2
        planar = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        rate = f.mSampleRate
        rack = RackProcessor(strip,rate:rate)
        attack = 1 - exp(-1 / (0.006 * rate)); release = 1 - exp(-1 / (0.12 * rate))
        reset()
    }
    func process(_ bufferList: UnsafeMutablePointer<AudioBufferList>, count frames: Int, range: CMTimeRange) {
        guard enabled, frames > 0 else { return }
        let list = UnsafeMutableAudioBufferListPointer(bufferList)
        guard !list.isEmpty, let l = list[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let step = stereo && !planar ? 2 : 1
        var count = min(frames, Int(list[0].mDataByteSize) / (MemoryLayout<Float>.stride * step))
        var r: UnsafeMutablePointer<Float>?
        if stereo {
            if planar {
                guard list.count > 1 else { return }
                r = list[1].mData?.assumingMemoryBound(to: Float.self)
                count = min(count, Int(list[1].mDataByteSize) / MemoryLayout<Float>.stride)
            } else { r = l+1 }
        }
        run(l,r,count:count,step:step,frames:frames,range:range)
    }

    /// Use the same filters after summation, keeping their state across blocks.
    func prepareStereo() {
        prepare(AudioStreamBasicDescription(mSampleRate:48000,mFormatID:kAudioFormatLinearPCM,
            mFormatFlags:kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,mBytesPerPacket:8,
            mFramesPerPacket:1,mBytesPerFrame:8,mChannelsPerFrame:2,mBitsPerChannel:32,mReserved:0))
    }
    func processStereo(_ buffer:inout [Float],start:Int,count:Int) {
        guard count>0,buffer.count>=2*count else { return }
        let range = CMTimeRange(start:CMTime(value:Int64(start),timescale:48000),duration:CMTime(value:Int64(count),timescale:48000))
        let level = strip.mute ? 0:Float(pow(10.0,strip.decibels/20))
        buffer.withUnsafeMutableBufferPointer { ptr in
            guard let l = ptr.baseAddress else { return }
            if applyEQ { run(l,l+1,count:count,step:2,frames:count,range:range) }
            if level != 1 { for i in 0..<(count*2) { l[i] *= level } }
        }
    }
    private func run(_ l:UnsafeMutablePointer<Float>,_ r:UnsafeMutablePointer<Float>?,count:Int,step:Int,frames:Int,range:CMTimeRange) {
        let automation = !envelopeMap.isEmpty
        let start = (automation || ride.active) && range.start.isNumeric ? range.start.seconds : 0
        let secondsPerSample = (automation || ride.active) && range.duration.isNumeric && range.duration.seconds > 0
            ? range.duration.seconds / Double(frames) : 1/rate
        if automation { envelopeMap.seek(start) }
        ride.seek(start)
        for i in 0..<count {
            let slot = i*step
            if automation {
                let level = envelopeMap.value(start + Double(i)*secondsPerSample)
                l[slot] *= level; r?[slot] *= level
            }
            var aa = l[slot], bb = r?[slot] ?? l[slot]
            if patch.processing {
                switch patch.routing {
                case .stereo: break
                case .mono: aa = (aa + bb)/2; bb = aa
                case .left: bb = aa
                case .right: aa = bb
                case .swap: swap(&aa,&bb)
                case .difference: aa = (aa-bb)/2; bb = aa
                }
                if patch.inverted { aa = -aa; bb = -bb }
            }
            if !applyEQ { l[slot] = aa; r?[slot] = bb; continue }
            var a = left.run(aa), b = right.run(bb)
            if applyRack { (a,b) = rack.input(a,b) }
            var gain = 1.0
            if factor < 0 {
                let peak = max(abs(a), abs(b))
                envelope += (peak - envelope) * (peak > envelope ? attack : release)
                if envelope > threshold { gain = pow(envelope / threshold, factor) }
            }
            let v = ride.value(start + Double(i)*secondsPerSample)
            let balance = (pan + v.pan).clamped(to:-1...1)
            gain *= v.gain
            a *= gain * (stereo ? 1 - max(0,balance) : 1)
            b *= gain * (1 + min(0,balance))
            if applyRack { (a,b) = rack.output(a,b,send:v.send) }
            l[slot] = Float(a)
            r?[slot] = Float(b)
        }
    }
}

/// AVPlayer と AVAssetReader の両方で同じ処理を使う。ミックスを交換した際の解放は tap が行う。
enum ChannelTap {
    static func make(_ s: ChannelStrip, patch:AudioPatch = .init(), points: [CompositionBuilder.GainPoint] = []) -> MTAudioProcessingTap? {
        guard s.hasProcessing || patch.processing || !points.isEmpty else { return nil }
        let retained = Unmanaged.passRetained(ChannelProcessor(s,patch:patch, points: points))
        var cb = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: retained.toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in
                Unmanaged<ChannelProcessor>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<ChannelProcessor>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
            },
            unprepare: { _ in },
            process: { tap, count, flags, buffers, frames, out in
                frames.pointee = 0
                var range = CMTimeRange.invalid
                let status = MTAudioProcessingTapGetSourceAudio(tap, count, buffers, out, &range, frames)
                guard status == noErr, frames.pointee > 0 else { frames.pointee = 0; return }
                let state = Unmanaged<ChannelProcessor>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                if (flags | out.pointee) & kMTAudioProcessingTapFlag_StartOfStream != 0 { state.reset() }
                state.process(buffers, count: frames.pointee, range: range)
            })
        var result: MTAudioProcessingTap?
        let status: OSStatus
        if #available(macOS 27, *), let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) {
            status = MTAudioProcessingTapCreateWithPreferredFormat(nil, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, format.formatDescription, &result)
        } else {
            status = MTAudioProcessingTapCreate(nil, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, &result)
        }
        if status != noErr { retained.release(); return nil }
        return result
    }
}
