import AVFoundation
import Foundation

/// MIDI 再生用の小さな音源。発音中の最大 128 音だけを保持し、長い曲もブロック単位で書き出す。
private final class ScorePlayer {
    static let rate = 44100.0
    struct Channel {
        var part:MidiScore.Part
        var volume = 1.0, expression = 1.0, pan = 0.0
        var pitch = 1.0, vibrato = 0.0, pedal = false
        var program:Int
        mutating func apply(_ c:MidiScore.Control) {
            switch c.number {
            case 1: vibrato = Double(c.value)/127
            case 7: volume = Double(c.value)/127
            case 10: pan = ((Double(c.value)-64)/63).clamped(to:-1...1)
            case 11: expression = Double(c.value)/127
            case 64: pedal = c.value >= 64
            case 121: volume = 1;expression = 1;pan = 0;pitch = 1;vibrato = 0;pedal = false
            case 128: pitch = pow(2,(Double(c.value)-8192)/49152)
            case 129: program = c.value
            default: break
            }
        }
    }
    struct Voice {
        let row:Int, start:Int, end:Int
        let frequency:Double,gain:Double,decay:Double,release:Double
        let sound:BeatPattern.Sound
        var drum:[Float]?
        var phase = 0.0, lifted:Int?
        init(_ row:Int,_ tone:BeatPattern.Sound,_ n:MidiScore.Note,_ a:Int,_ b:Int,drum:[Float]?) {
            self.row = row; start = a; end = b
            sound = tone;self.drum = drum;frequency = Osc.hz(Double(n.key))/ScorePlayer.rate
            gain = pow(Double(n.velocity)/127,1.46)*0.42
            let seconds:Double, tail:Double
            switch tone {
            case .bass: seconds = 2.4; tail = 0.09
            case .keys: seconds = 1.25; tail = 0.4
            case .synth: seconds = 22; tail = 0.18
            case .marimba: seconds = 0.33; tail = 0.14
            case .pluck: seconds = 0.52; tail = 0.22
            case .bell: seconds = 1.04; tail = 0.46
            default: seconds = 1.3; tail = 0.19
            }
            decay = 1/(seconds*ScorePlayer.rate); release = 1/(tail*ScorePlayer.rate)
        }
        @inline(__always) func wave(_ x:Double) -> Double {
            func sine(_ h:Double) -> Double { frequency*h < 0.48 ? Double(Osc.sine(x*h)) : 0 }
            let root = sine(1)
            switch sound {
            case .keys: return 0.8*root+0.15*sine(2.002)+0.16*sine(5.03)
            case .bass: return 0.9*root+0.21*sine(2)+0.09*sine(3)
            case .synth: return 0.61*root+0.3*sine(1.003)+0.22*sine(2)+0.16*sine(3)+0.12*sine(4)
            case .bell: return 0.67*root+0.23*sine(2.76)+0.18*sine(5.406)
            case .pluck: return 0.7*root+0.25*sine(2)+0.21*sine(3)+0.09*sine(5)
            case .marimba: return 0.91*root+0.17*sine(4.015)+0.05*sine(10.1)
            default: return 0.74*root+0.23*sine(2.0009)+0.09*sine(3.0012)+0.07*sine(4.003)
            }
        }
        mutating func add(_ channel:Channel,_ a:Int,_ b:Int,_ out:UnsafePointer<UnsafeMutablePointer<Float>>,_ base:Int) -> Bool {
            let balance = ((channel.pan+channel.part.pan).clamped(to:-1...1)+1)*Double.pi/4
            let scale = gain*channel.volume*channel.expression*channel.part.level
            let left = Float(cos(balance)*scale),right = Float(sin(balance)*scale)
            let freq = frequency*channel.pitch
            let drumEnd = drum.map { $0.count + start } ?? Int.max
            var level = exp(-Double(a-start)*decay)
            let step = exp(-decay)
            for i in a..<b {
                let v:Float
                if let drum {
                    guard i < drumEnd else { return false }
                    v = drum[i-start]
                } else {
                    if i >= end && !channel.pedal && lifted == nil { lifted = i }
                    let tail = lifted.map { max(0,1-Double(i-$0)*release) } ?? 1
                    if tail <= 0 || level < 0.000001 { return false }
                    let amp = min(1,Double(i-start)/88)*level*tail*tail
                    v = Float(wave(phase)*amp)
                    let vibrato = channel.vibrato > 0 ? 0.014*channel.vibrato*Double(Osc.sine(Double(i)*5.5/ScorePlayer.rate)) : 0
                    phase += freq*(1+vibrato);level *= step
                }
                out[0][i-base] += left*v
                out[1][i-base] += right*v
            }
            return true
        }
    }
    private struct Event {
        let at:Int,row:Int,end:Int
        var note:MidiScore.Note? = nil,control:MidiScore.Control? = nil
    }
    private var events = [Event]()
    private var channels = [Channel](),voices = [Voice]()
    private var next = 0, drums = [BeatPattern.Sound:[Float]]()
    let frames:Int
    init(_ score:MidiScore) throws {
        try score.validate()
        guard !score.audible.isEmpty, score.duration > 0 && score.duration <= 10800 else {
            throw StudioError("鳴らすパートを選んでください。1 クリップの音声化は 3 時間以内です。")
        }
        let clock = score.clock
        func frame(_ tick:Int) -> Int { Int((clock.time(tick)*Self.rate).rounded()) }
        frames = max(1,frame(score.extent))
        for (row,t) in score.audible.enumerated() {
            channels.append(Channel(part:t,program:t.program))
            for c in t.controls { events.append(Event(at:frame(c.tick),row:row,end:0,control:c)) }
            for n in t.notes { events.append(Event(at:frame(n.tick),row:row,end:max(frame(n.tick)+1,frame(n.end)),note:n)) }
        }
        events.sort { $0.at < $1.at }
    }
    func render(_ out:UnsafePointer<UnsafeMutablePointer<Float>>,base:Int,n:Int) {
        for c in 0..<2 { out[c].update(repeating:0,count:n) }
        var pos = base
        while pos < base+n {
            while next < events.count && events[next].at <= pos {
                let e = events[next],row = e.row;next += 1
                if let ctl = e.control {
                    channels[row].apply(ctl)
                    if [120,123].contains(ctl.number) { voices.removeAll { $0.row == row } }
                }
                if let note = e.note {
                    let tone = channels[row].part.sound(note.key,program:channels[row].program)
                    if !tone.pitched && drums[tone] == nil { drums[tone] = tone.samples(note:note.key,duration:0.2) }
                    if voices.count >= 128 { voices.removeFirst() }
                    voices.append(Voice(row,tone,note,pos,e.end,drum:drums[tone]))
                }
            }
            let stop = min(base+n,next < events.count ? events[next].at : frames)
            for i in voices.indices.reversed() {
                let r = voices[i].row
                if !voices[i].add(channels[r],pos,stop,out,base) { voices.remove(at:i) }
            }
            pos = stop
        }
        for i in 0..<n {
            let fade = Float(min(1,Double(frames-base-i-1)/176))
            for ch in 0..<2 {
                let x = out[ch][i]
                out[ch][i] = x/(1+abs(x)*0.65)*fade
            }
        }
    }
}

public extension MidiScore {
    func writeSound(to url:URL,progress:(Double)->Void = { _ in }) throws {
        let player = try ScorePlayer(self)
        let settings:[String:Any] = [AVFormatIDKey:kAudioFormatAppleLossless,AVSampleRateKey:44100,AVNumberOfChannelsKey:2,AVEncoderBitDepthHintKey:24]
        let file = try AVAudioFile(forWriting:url,settings:settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        defer { file.close() }
        guard let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:8192),let out = pcm.floatChannelData else { throw StudioError("演奏用バッファを用意できません。") }
        var step = -1
        for i in stride(from:0,to:player.frames,by:8192) {
            try Task.checkCancellation()
            let n = min(8192,player.frames-i)
            pcm.frameLength = AVAudioFrameCount(n);player.render(out,base:i,n:n)
            try file.write(from:pcm)
            if (i+n)*200/player.frames != step { step = (i+n)*200/player.frames;progress(Double(step)/200) }
        }
    }
    /// 鍵盤単体の試聴。編集データに音は追加しない。
    static func audition(_ part:Part,key:Int,velocity:Int) -> [Float] {
        let pitch = key.clamped(to:0...127)
        return part.sound(pitch).samples(note:pitch,duration:0.35).map { $0*Float(velocity.clamped(to:1...127))/220 }
    }
}

