import Foundation
import KomaCore

struct RideCursor {
    private struct Node {
        let time:Double, level:Double, pan:Double, send:Double
        let step:Double, pl:Double, pp:Double, ps:Double
    }
    private var nodes:[Node] = []
    private var cursor = 0
    let active:Bool
    init(_ s:ChannelStrip) {
        let keys = s.bypass ? [] : s.keys
        active = !keys.isEmpty
        for i in keys.indices {
            let a = keys[i], b = keys[min(i+1,keys.count-1)]
            let step = b.sample > a.sample && !a.hold ? 1/(b.seconds-a.seconds) : 0
            nodes.append(Node(time:a.seconds,level:a.gain,pan:a.pan,send:a.send,step:step,
                              pl:b.gain-a.gain,pp:b.pan-a.pan,ps:b.send-a.send))
        }
    }
    mutating func seek(_ time:Double) {
        guard active else { return }
        if nodes[cursor].time <= time && (cursor+1 >= nodes.count || nodes[cursor+1].time > time) { return }
        var lo = 0, hi = nodes.count
        while hi-lo > 1 { let i = (hi+lo)/2; if nodes[i].time > time { hi = i } else { lo = i } }
        cursor = lo
    }
    mutating func value(_ time:Double) -> (gain:Double,pan:Double,send:Double) {
        guard active else { return (1,0,1) }
        while cursor+1 < nodes.count && time >= nodes[cursor+1].time { cursor += 1 }
        let v = nodes[cursor]
        let t = max(0,(time-v.time)*v.step)
        return (v.level + t*v.pl,v.pan + t*v.pp,v.send + t*v.ps)
    }
}

private struct DelayLine {
    var buffer:[Double]
    var index = 0, ready = false
    let feedback:Double
    init(_ seconds:Double,_ rate:Double,_ decay:Double = 1) {
        buffer = [Double](repeating:0,count:max(1,Int((seconds*rate).rounded())))
        feedback = pow(0.001, seconds/decay)
    }
    var read:Double { ready ? buffer[index] : 0 }
    mutating func push(_ v:Double) {
        buffer[index] = abs(v) < 1e-22 ? 0 : v
        index += 1
        if index == buffer.count { index = 0; ready = true }
    }
    mutating func reset() { index = 0; ready = false }
}

private struct Tone {
    var hp:Biquad, detector:Biquad
    var prev = 0.0
    init(_ freq:Double,_ rate:Double) {
        hp = freq > 0 ? .highPass(min(0.42,freq/rate)*48000) : Biquad(1,0,0,0,0)
        detector = .highPass(min(0.4,4900/rate)*48000)
    }
}

/// 高域の成分を検出するディエッサー、ヒステリシス付きゲート、ステレオディレイ、
/// 4本の遅延線を直交行列でつなぐ残響。処理を始める前に遅延線を確保する。
struct RackProcessor {
    private let fx:SoundRack
    private let attack,release,threshold,limit,fast,slow,feedback:Double
    private var toneL:Tone, toneR:Tone
    private var echoL:DelayLine, echoR:DelayLine
    private var a:DelayLine,b:DelayLine,c:DelayLine,d:DelayLine
    private var level = 0.0, gate = 0.0, ess = 0.0, reduction = 1.0
    private var opened = false
    init(_ strip:ChannelStrip,rate:Double) {
        let s = strip.bypass ? SoundRack() : strip.rack
        fx = s
        threshold = s.gate <= -90 ? 0 : pow(10,s.gate/20)
        limit = s.ceiling.map { pow(10,$0/20) } ?? 0
        toneL = Tone(s.highPass,rate); toneR = toneL
        let dur = s.echo > 0 ? s.time.clamped(to:0.01...2) : 0
        echoL = DelayLine(dur,rate); echoR = DelayLine(dur,rate); feedback = s.feedback.clamped(to:0...0.92)
        a = DelayLine(s.room > 0 ? 0.0297 : 0,rate,s.decay)
        b = DelayLine(s.room > 0 ? 0.0371 : 0,rate,s.decay)
        c = DelayLine(s.room > 0 ? 0.0411 : 0,rate,s.decay)
        d = DelayLine(s.room > 0 ? 0.0437 : 0,rate,s.decay)
        attack = 1-exp(-1/(0.002 * rate)); release = 1-exp(-1/(0.055 * rate))
        fast = 1-exp(-1/(0.0006 * rate)); slow = 1-exp(-1/(0.09 * rate))
    }
    mutating func reset() {
        level = 0; gate = 0; ess = 0; opened = false; reduction = 1
        toneL.hp.z1 = 0; toneL.hp.z2 = 0; toneL.detector.z1 = 0; toneL.detector.z2 = 0
        toneL.prev = 0; toneR = toneL
        echoL.reset(); echoR.reset(); a.reset(); b.reset(); c.reset(); d.reset()
    }
    mutating func input(_ l:Double, _ r:Double) -> (Double,Double) {
        var x = l, y = r
        if fx.highPass > 0 { x = toneL.hp.run(x); y = toneR.hp.run(y) }
        if threshold > 0 {
            let v = max(abs(x),abs(y))
            level += (v - level) * (v > level ? fast : release)
            opened = level > threshold * (opened ? 0.66 : 1)
            gate += ((opened ? 1 : 0) - gate) * (opened ? attack : release)
            x *= gate; y *= gate
        }
        if fx.sibilance > 0 {
            let hl = toneL.detector.run(x), hr = toneR.detector.run(y)
            let hi = max(abs(hl),abs(hr))
            let detector = max(0,hi - 0.18*max(abs(x),abs(y)))
            ess += (detector-ess)*(detector > ess ? fast : release)
            let ratio = (ess*16).clamped(to:0...1)*fx.sibilance*0.92
            // 一次フィルターで位相の揃った高域だけを抑える。
            toneL.prev += 0.36*(x-toneL.prev); toneR.prev += 0.36*(y-toneR.prev)
            x += (toneL.prev-x)*ratio; y += (toneR.prev-y)*ratio
        }
        let mid = (x+y)*0.5, side = (x-y)*0.5*fx.width
        return (mid+side,mid-side)
    }
    mutating func output(_ l:Double,_ r:Double,send:Double) -> (Double,Double) {
        var x = l, y = r
        if fx.echo > 0 {
            let p = echoL.read, q = echoR.read
            echoL.push(send*l+feedback*q); echoR.push(send*r+feedback*p)
            x += p*fx.echo; y += q*fx.echo
        }
        if fx.room > 0 {
            let p = a.read, q = b.read, u = c.read, v = d.read
            a.push(0.5*(send*l+a.feedback*(p+q+u+v)))
            b.push(0.5*(send*r+b.feedback*(p-q+u-v)))
            c.push(0.5*(send*r+c.feedback*(p+q-u-v)))
            d.push(0.5*(send*l+d.feedback*(p-q-u+v)))
            x += (p+u)*fx.room; y += (q+v)*fx.room
        }
        if limit > 0 {
            let target = min(1,limit / max(1e-12,max(abs(x),abs(y))))
            reduction += (target-reduction) * (target < reduction ? 1 : slow)
            x *= reduction; y *= reduction
        }
        return (x,y)
    }
}

