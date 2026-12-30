import Foundation

/// Post-fader sends are expressed as dB. The order of buses is also the
/// signal order. A bus may receive any role or an earlier bus, never itself.
public struct Submix: Codable, Equatable, Sendable {
    public struct Bus: Codable, Identifiable, Equatable, Sendable {
        public var id = UUID()
        public var name: String
        public var inputs: [String:Double] = [:]
        public var strip = ChannelStrip()
        public var main = true
        public init(_ name:String) { self.name = name }
        public var key:String { id.uuidString }
    }
    public var buses:[Bus] = []
    public var master = ChannelStrip()
    public init() {}
    public static var starting:Self {
        var value = Self()
        var dialogue = Bus("会話"), bed = Bus("音楽と効果音")
        dialogue.inputs = [AudioRole.voice.rawValue:0,AudioRole.original.rawValue:0]
        bed.inputs = [AudioRole.music.rawValue:0,AudioRole.effect.rawValue:0]
        value.buses = [dialogue,bed]
        return value
    }
    public mutating func remove(_ id:UUID) {
        buses.removeAll { $0.id == id }
        for i in buses.indices { buses[i].inputs[id.uuidString] = nil }
    }
    public func validate() throws {
        func check(_ s:ChannelStrip) -> Bool {
            s.valid && (-60...12).contains(s.decibels) && (-1...1).contains(s.balance) &&
            [s.bass,s.middle,s.treble].allSatisfy { (-24...24).contains($0) } &&
            (-60...0).contains(s.threshold) && (1...20).contains(s.ratio)
        }
        guard (1...16).contains(buses.count),check(master),Set(buses.map(\.id)).count == buses.count else {
            throw StudioError("サブミックスは 1〜16 本です。マスターとバスの重複を確認してください。")
        }
        var known = Set(AudioRole.allCases.map(\.rawValue))
        for b in buses {
            guard !b.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,b.name.count<=120,
                  check(b.strip), b.inputs.allSatisfy({ known.contains($0.key) && (-90...12).contains($0.value) }) else {
                throw StudioError("バスの名前と入力を確認してください。役割と前の段のバスだけを入力できます。")
            }
            known.insert(b.key)
        }
    }
    public func archive() throws -> Data { try validate();return try JSONEncoder().encode(self) }
    public static func read(_ data:Data) throws -> Self {
        guard data.count<=64*1024*1024 else { throw StudioError("ミックスの設定ファイルが大きすぎます。") }
        let v = try JSONDecoder().decode(Self.self,from:data)
        try v.validate();return v
    }
}
