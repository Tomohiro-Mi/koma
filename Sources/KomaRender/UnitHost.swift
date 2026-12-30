import AVFoundation
import Foundation
import KomaCore

/// UUID を指定するだけで外部コードを自動実行しない。ユーザーが選択した AU だけを
/// 一回の処理のためにロードし、作品には通常の音声ファイルとして渡す。
public struct InsertEffect:Identifiable,Equatable,Sendable {
    public struct Setting:Identifiable,Equatable,Sendable {
        public let id:UInt64
        public let name:String
        public let lower:Double
        public let upper:Double
        public let defaultValue:Double
        public var value:Double
        public var unit:String
    }
    public struct Choice:Identifiable,Hashable,Sendable {
        public var id:String { "\(kind)-\(code)-\(vendor)" }
        public let name:String
        public let developer:String
        public let kind:UInt32,code:UInt32,vendor:UInt32
        public var system:Bool { vendor == kAudioUnitManufacturer_Apple }
        fileprivate var spec:AudioComponentDescription {
            .init(componentType:kind,componentSubType:code,componentManufacturer:vendor,componentFlags:0,componentFlagsMask:0)
        }
        public init(_ name:String,_ code:UInt32,kind:UInt32 = kAudioUnitType_Effect,vendor:UInt32 = kAudioUnitManufacturer_Apple,by:String = "Apple") {
            self.name = name;self.kind=kind;self.code=code;self.vendor=vendor;developer=by
        }
        public static var pitch:Self { .init("音程を変更",kAudioUnitSubType_NewTimePitch,kind:kAudioUnitType_FormatConverter) }
    }
    public let id = UUID()
    public let choice:Choice
    public var bypass = false
    public var parameters:[Setting]

    public static func available() -> [Choice] {
        let match = AudioComponentDescription(componentType:kAudioUnitType_Effect,componentSubType:0,componentManufacturer:0,componentFlags:0,componentFlagsMask:0)
        let found = AVAudioUnitComponentManager.shared().components(matching:match)
        var seen = Set<String>()
        return [.pitch]+found.map { unit -> Choice in
            let d = unit.audioComponentDescription
            return Choice(unit.name,d.componentSubType,kind:d.componentType,vendor:d.componentManufacturer,by:unit.manufacturerName)
        }.filter { seen.insert($0.id).inserted }.sorted {
            if $0.system != $1.system { return $0.system }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    private static func unit(_ choice:Choice) async throws -> AVAudioUnit {
        if choice == .pitch { return AVAudioUnitTimePitch() }
        guard choice.kind == kAudioUnitType_Effect else { throw StudioError("Audio Unit エフェクトを選んでください。") }
        let node = try await AVAudioUnit.instantiate(with:choice.spec,options:choice.system ? [] : .loadOutOfProcess)
        try Task.checkCancellation()
        return node
    }
    public static func describe(_ choice:Choice) async throws -> InsertEffect {
        let node = try await unit(choice)
        let rows = node.auAudioUnit.parameterTree?.allParameters ?? []
        let list = rows.compactMap { p -> Setting? in
            guard p.flags.contains(.flag_IsWritable),p.minValue.isFinite,p.maxValue.isFinite,p.value.isFinite,p.maxValue > p.minValue else { return nil }
            if choice == .pitch && p.address == AUParameterAddress(kNewTimePitchParam_Rate) { return nil }
            let value = Double(p.value)
            let name = p.displayName
            let suffix:String = switch p.unit {
            case .hertz:"Hz";case .decibels:"dB";case .seconds:"秒";case .milliseconds:"ms"
            case .percent:"%";case .cents:"cent";default:p.unitName ?? ""
            }
            return Setting(id:p.address,name:name,lower:Double(p.minValue),upper:Double(p.maxValue),defaultValue:value,value:value,unit:suffix)
        }
        return Self(choice:choice,parameters:list)
    }
    private final class Nodes:@unchecked Sendable {
        var units = [AVAudioUnit]()
    }
    public static func apply(_ inserts:[InsertEffect],source:URL,destination:URL,tail:Double = 0,wet:Double = 1,
                             progress:@escaping @Sendable (Double)->Void = { _ in }) async throws {
        let kept = inserts.filter { !$0.bypass }
        guard (1...12).contains(kept.count),(0...15).contains(tail),(0...1).contains(wet) else { throw StudioError("有効なエフェクトを 1〜12 個選んでください。") }
        guard destination.pathExtension.lowercased() == "wav", !FileManager.default.fileExists(atPath:destination.path) else { throw CocoaError(.fileWriteFileExists) }
        let loaded = Nodes()
        for input in kept {
            let n = try await unit(input.choice)
            for s in input.parameters {
                if !s.value.isFinite || s.defaultValue == s.value { continue }
                if let p = n.auAudioUnit.parameterTree?.parameter(withAddress:s.id) {
                    p.value = Float(s.value.clamped(to:s.lower...s.upper))
                }
            }
            loaded.units.append(n)
        }
        let tmp = destination.deletingLastPathComponent().appendingPathComponent(".koma-au-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at:tmp) }
        try await MediaWork.perform { flag in
            try process(loaded.units,source:source,destination:tmp,tail:tail,wet:Float(wet),flag:flag,progress:progress)
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at:tmp,to:destination)
    }
    private static func process(_ units:[AVAudioUnit],source:URL,destination:URL,tail:Double,wet:Float,flag:MediaWork.Cancellation,progress:@Sendable (Double)->Void) throws {
        let file = try AVAudioFile(forReading:source)
        let direct = try AVAudioFile(forReading:source)
        let fmt = file.processingFormat
        guard fmt.channelCount == 2 && fmt.sampleRate == 48000 && file.length > 0 else { throw StudioError("処理元には 48 kHz ステレオ音声が必要です。") }
        let engine = AVAudioEngine(),player = AVAudioPlayerNode()
        engine.attach(player)
        var upstream:AVAudioNode = player
        for n in units {
            engine.attach(n);engine.connect(upstream,to:n,format:fmt);upstream=n
        }
        engine.connect(upstream,to:engine.mainMixerNode,format:fmt)
        let frames = Int(file.length)+(Int((tail*fmt.sampleRate).rounded()))
        guard frames <= (Int(UInt32.max)-4096)/8 else { throw StudioError("3 時間以内に区間を分けてください。") }
        try engine.enableManualRenderingMode(.offline,format:fmt,maximumFrameCount:2048)
        defer { player.stop();engine.stop();engine.disableManualRenderingMode() }
        guard let buffer = AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:2048),let dry = AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:2048),
              let out = buffer.floatChannelData,let original = dry.floatChannelData else { throw StudioError("エフェクトのバッファを用意できません。") }
        player.scheduleFile(file,at:nil,completionHandler:nil)
        let result = try AVAudioFile(forWriting:destination,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:48000,
                AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:false,AVNumberOfChannelsKey:2])
        defer { result.close() }
        try engine.start();player.play()
        let delay = units.reduce(0.0) { $0 + $1.auAudioUnit.latency }
        guard (0...10).contains(delay) else { throw StudioError("エフェクトの遅延が対応範囲を超えています。") }
        var skip = Int((delay*fmt.sampleRate).rounded()),written = 0,stalled = 0, status = -1
        while written < frames {
            try flag.check()
            let n = AVAudioFrameCount(min(2048,skip > 0 ? skip : frames-written))
            let state = try engine.renderOffline(n,to:buffer)
            if state == .cannotDoInCurrentContext && stalled < 32 { stalled += 1;continue }
            guard state == .success && buffer.frameLength > 0 else { throw StudioError("このエフェクトはオフラインのステレオ処理に対応していません。") }
            stalled = 0
            let count = Int(buffer.frameLength)
            if skip > 0 { skip -= count;continue }
            dry.frameLength = 0
            if wet < 1 && direct.framePosition < direct.length { try direct.read(into:dry,frameCount:buffer.frameLength) }
            for c in 0..<2 {
                for i in 0..<count {
                    let x = out[c][i]
                    guard x.isFinite else { throw StudioError("エフェクトが正しい音声を返しませんでした。") }
                    out[c][i] = wet*x+(i < dry.frameLength ? (1-wet)*original[c][i] : 0)
                }
            }
            try result.write(from:buffer)
            written += count
            let step = written*200/frames
            if step != status { status=step;progress(Double(step)/200) }
        }
    }
}

