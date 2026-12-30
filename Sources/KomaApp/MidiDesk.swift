import AVFoundation
import KomaCore
import KomaRender
import SwiftUI

/// MIDI パートの録音、試聴と編集履歴。確定操作の前は作品の音を変更しない。
@MainActor @Observable final class MidiDesk {
    var score = MidiScore()
    var baseline = MidiScore()
    var changed:Bool { score != baseline }
    var part = 0
    var selected = Set<UUID>()
    var page = 0
    var low = 55
    var steps = 4
    var bars = 2
    var cursor = 0
    var velocity = 96
    var newLength = 1
    var extend = false
    var erase = false
    var saved = [MidiScore]()
    var future = [MidiScore]()
    var job = ToolTask()
    var tab = 0
    var playing = false
    var inputs = [MidiInputPort.Input]()
    var input:UInt32 = 0
    var recording = false
    var autoGrid = false
    var track:MidiScore.Part { score.parts[part.clamped(to:0...(score.parts.count-1))] }
    var selectedNote:MidiScore.Note? { track.notes.first { selected.contains($0.id) } }
    var quantum:Int { max(1,Int((Double(score.division)/Double(max(1,steps))).rounded())) }
    var span:Int { score.division*4*bars }
    var ticks:Range<Int> { let a = page*span;return a..<(a+span) }
    var canUndo:Bool { !saved.isEmpty }
    var canRedo:Bool { !future.isEmpty }
    @ObservationIgnored private var player:AVAudioPlayer?
    @ObservationIgnored private var clockTask:Task<Void,Never>?
    @ObservationIgnored private var engine:AVAudioEngine?
    @ObservationIgnored private var players = [AVAudioPlayerNode]()
    @ObservationIgnored private var voice = 0
    @ObservationIgnored private var port = MidiInputPort()
    @ObservationIgnored private var take:MidiTake?
    @ObservationIgnored private var lastKey:String?
    @ObservationIgnored private var lastTime = 0.0
    @ObservationIgnored private var session = UUID()
    func use(_ value:MidiScore,original:Bool) {
        stop()
        if original { saved = []; future = [];baseline = value;score = value }
        else { edit { $0 = value } }
        part = score.parts.firstIndex { !$0.notes.isEmpty } ?? 0
        focusPart()
    }
    func focusPart() {
        selected = []
        let first = track.notes.min { $0.tick < $1.tick }
        cursor = first?.tick ?? 0
        page = cursor/span
        low = ((first?.key ?? 64)-7).clamped(to:0...112)
    }
    func edit(_ key:String? = nil,_ update:(inout MidiScore)->Void) {
        var copy = score
        update(&copy)
        guard copy != score else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if key == nil || key != lastKey || now-lastTime > 0.8 {
            saved.append(score)
            let limit = max(4,min(50,200_000/max(1,score.count)))
            if saved.count > limit { saved.removeFirst(saved.count-limit) }
        }
        lastTime = now;lastKey = key;future = []
        score = copy
        if playing { haltAudio() }
    }
    func revise(_ key:String? = nil,_ update:(inout MidiScore.Part)->Void) {
        let i = part
        guard score.parts.indices.contains(i) else { return }
        edit(key) { update(&$0.parts[i]) }
    }
    func undo(_ forwards:Bool) {
        if forwards {
            guard let s = future.popLast() else { return }
            saved.append(score);score = s
        } else {
            guard let s = saved.popLast() else { return }
            future.append(score);score = s
        }
        lastKey = nil;part = min(part,score.parts.count-1);selected = [];haltAudio()
    }
    func updateNotes(_ name:String,_ transform:(inout MidiScore.Note)->Void) {
        revise(name) { t in
            for i in t.notes.indices where selected.contains(t.notes[i].id) { transform(&t.notes[i]) }
        }
    }
    func removeSelected() { revise { t in t.notes.removeAll { selected.contains($0.id) } };selected = [] }
    func duplicateNotes() {
        let notes = track.notes.filter { selected.contains($0.id) }
        guard let a = notes.map(\.tick).min(),let b = notes.map(\.end).max() else { return }
        var copy = notes
        let delta = max(quantum,((b-a+quantum-1)/quantum)*quantum)
        guard b+delta <= MidiScore.maxTick else { return }
        for i in copy.indices { copy[i].id = UUID();copy[i].tick += delta }
        revise { $0.notes += copy }
        selected = Set(copy.map(\.id));cursor = a+delta;page = cursor/span
    }
    func add(at tick:Int,key:Int,length:Int) {
        guard tick >= 0,tick < MidiScore.maxTick,(0...127).contains(key),score.count < 100000 else { return }
        let n = MidiScore.Note(tick:tick,length:max(1,min(MidiScore.maxTick-tick,length)),key:key,velocity:velocity)
        revise { $0.notes.append(n) }
        selected = [n.id];cursor = tick
        audition(key,velocity:velocity)
    }
    func controls(_ name:String,_ path:WritableKeyPath<MidiScore.Part,Double>) -> Binding<Double> {
        Binding(get:{ self.track[keyPath:path] },set:{ new in self.revise(name) { $0[keyPath:path] = new } })
    }
    func audition(_ key:Int,velocity:Int) {
        let play = track
        if engine == nil {
            let e = AVAudioEngine()
            guard let mono = AVAudioFormat(standardFormatWithSampleRate:44100,channels:1) else { return }
            var list = [AVAudioPlayerNode]()
            for _ in 0..<8 {
                let v = AVAudioPlayerNode()
                e.attach(v);e.connect(v,to:e.mainMixerNode,format:mono)
                list.append(v)
            }
            do { try e.start() } catch { job.failure = error.localizedDescription;return }
            engine = e; players = list
        }
        voice = (voice+1)%players.count
        let index = voice
        Task {
            let samples = await Task.detached(priority:.userInitiated) { MidiScore.audition(play,key:key,velocity:velocity) }.value
            guard let engine,engine.isRunning,players.indices.contains(index),
                  let f = AVAudioFormat(standardFormatWithSampleRate:44100,channels:1),
                  let b = AVAudioPCMBuffer(pcmFormat:f,frameCapacity:AVAudioFrameCount(samples.count)),
                  let base = b.floatChannelData?[0] else { return }
            b.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { ptr in if let p = ptr.baseAddress { base.update(from:p,count:samples.count) } }
            sound(players[index],buffer:b,level:play.level,pan:play.pan)
        }
    }
    private func sound(_ node:AVAudioPlayerNode,buffer:AVAudioPCMBuffer,level:Double,pan:Double) {
        node.stop();node.volume = Float(level*0.5);node.pan = Float(pan)
        node.scheduleBuffer(buffer,completionHandler:nil);node.play()
    }
    func play() {
        haltAudio()
        let v = score
        guard !v.audible.isEmpty else { job.failure = "試聴する音を置いてください。"; return }
        job.run("演奏を用意しています") { [self] _ in
            let file = try await Task.detached(priority:.userInitiated) {
                try BuiltInAudio.file(BuiltInAudio.score(v).path)
            }.value
            try Task.checkCancellation()
            let p = try AVAudioPlayer(contentsOf:file)
            let clock = v.clock,from = clock.time(self.cursor)
            p.currentTime = from < p.duration-0.025 ? from : 0
            guard p.play() else { throw StudioError("演奏を開始できません。") }
            self.player = p;self.playing = true
            self.clockTask = Task { [weak self] in
                while p.isPlaying && !Task.isCancelled {
                    if let self {
                        self.cursor = clock.tick(p.currentTime);self.page = self.cursor/self.span
                    }
                    try? await Task.sleep(for:.milliseconds(38))
                }
                if !Task.isCancelled { self?.playing = false; self?.player = nil }
            }
            return ""
        }
    }
    func haltAudio() { clockTask?.cancel();clockTask = nil;player?.stop();player = nil;playing = false }
    func scan() {
        inputs = MidiInputPort.sources()
        if !inputs.contains(where:{ $0.id == input }) { input = inputs.first?.id ?? 0 }
    }
    func record() {
        guard !recording else { finish(); return }
        haltAudio()
        let id = UUID(); session = id
        let start = ProcessInfo.processInfo.systemUptime
        take = MidiTake(score:score,at:cursor,start:start)
        do {
            try port.open(input) { [weak self] packet in
                Task { @MainActor in
                    guard let self,self.session == id,self.recording else { return }
                    self.take?.accept(packet)
                    if case let .down(key,velocity) = packet.action { self.audition(key,velocity:velocity) }
                }
            }
            recording = true;job.failure = "";job.status = ""
            clockTask = Task { [weak self] in
                while !Task.isCancelled {
                    if let self,let take = self.take {
                        self.cursor = take.tick(at:ProcessInfo.processInfo.systemUptime);self.page = self.cursor/self.span
                        if ProcessInfo.processInfo.systemUptime-start > 10800 { self.finish(); break }
                    }
                    try? await Task.sleep(for:.milliseconds(45))
                }
            }
        } catch { port.close();take = nil;job.failure = error.localizedDescription }
    }
    func finish() {
        session = UUID();port.close();recording = false;haltAudio()
        guard var done = take else { return }
        take = nil
        done.finish(at:ProcessInfo.processInfo.systemUptime)
        selected = Set(done.notes.map(\.id))
        revise { t in
            t.notes += done.notes;t.controls += done.controls
            if autoGrid && !selected.isEmpty { t.quantize(selected,step:quantum) }
        }
        job.status = "\(done.notes.count) 音と \(done.controls.count) 個の操作を記録しました。"
    }
    func stop() {
        if recording { finish() }
        haltAudio();job.cancel();port.close()
        for p in players { p.stop() }
        players = [];engine?.stop();engine = nil
    }
}

