import Foundation
import KomaCore

/// Independent recordings keep their own sample clocks. Use wall time to assemble the first
/// edit, then align from a common slate, waveforms or explicit frame offsets without trimming.
public struct SessionTake: Identifiable, Sendable {
    public var id: UUID
    public var person: String
    public var item: MediaItem
    public var began: Date
    public var marks: [Double]
    public var tracks: Int
    public var correction: Int
    public var include = true
    public var muted = false
    public init(person:String,item:MediaItem,began:Date,tracks:Int,marks:[Double] = [],correction:Int = 0) {
        self.id = item.id; self.person = person; self.item = item; self.began = began
        self.tracks = tracks; self.marks = marks; self.correction = correction
    }
    public enum Sync: String, Sendable, CaseIterable, Identifiable {
        case wall = "収録開始日時", slate = "最初の合図", zero = "頭合わせ", waveform = "共通の音"
        public var id: String { rawValue }
    }
    public static func offsets(_ list:[Self],fps:FrameRate,sync:Sync) async throws -> [Int] {
        guard (1...1000).contains(fps),(1...64).contains(list.count),let first = list.first else { throw StudioError("収録素材を 1〜64 本選んでください。") }
        func frames(_ secs:Double) throws -> Int {
            guard secs.isFinite,abs(secs)<86_400*7 else { throw StudioError("収録日時が離れすぎています。頭合わせか合図でそろえてください。") }
            return Int((secs*Double(fps)).rounded())
        }
        var shifts = [Int]()
        if sync == .waveform {
            guard let left = await CameraSync.energy(first.item) else { throw StudioError("先頭のテイクから音声を読み取れません。") }
            shifts.append(0)
            for source in list.dropFirst() {
                try Task.checkCancellation()
                guard let right = await CameraSync.energy(source.item),
                      let match = CameraSync.align(left,right,fps:fps) else {
                    throw StudioError("「\(source.person)」で一致する音が特定できません。合図または手動調整を使ってください。")
                }
                shifts.append(match.offset)
            }
        } else {
            for t in list {
                switch sync {
                case .wall: shifts.append(try frames(t.began.timeIntervalSince(first.began)))
                case .slate:
                    guard let cue = t.marks.first,cue >= 0,cue<t.item.duration else { throw StudioError("「\(t.person)」で同期用の合図を指定してください。") }
                    shifts.append(try frames(-cue))
                default: shifts.append(0)
                }
            }
        }
        for i in list.indices {
            guard (-1_000_000...1_000_000).contains(list[i].correction) else { throw StudioError("補正するフレーム数が範囲外です。") }
            shifts[i] += list[i].correction
        }
        let origin = shifts.min() ?? 0
        return shifts.map { $0-origin }
    }

    @discardableResult public static func assemble(_ list:[Self],offsets:[Int],layout:WallLayout,name:String,into project:inout Project) throws -> UUID {
        guard !list.isEmpty,list.count == offsets.count,list.count <= 64,Set(list.map(\.id)).count == list.count else {
            throw StudioError("収録素材を 1〜64 本選び、開始位置を確認してください。")
        }
        var p = project
        let seq = try p.createSequence(name); p.isMagnetic = false
        let videos = list.filter { $0.item.kind == .video }.count
        let cells = videos > 1 ? layout.cells(count:videos,gap:0.005) : [.full]
        var picture: [Track] = [],sound: [Track] = []
        for (i,take) in list.enumerated() {
            var m = take.item
            let at = offsets[i]
            guard m.kind != .photo,!m.isMissing,m.duration > 0,m.duration <= 86400*7,(0...Int(Int32.max)).contains(at),
                  (0...64).contains(take.tracks),(!m.hasAudio || take.tracks > 0),take.marks.count <= 10_000 else {
                throw StudioError("「\(take.person)」のファイル・記録時間・音声構成を確認してください。")
            }
            let length = max(1,Int((m.duration * Double(p.fps)+0.0001).rounded(.down)))
            guard length <= Int(Int32.max)-at else { throw StudioError("シーケンスが長すぎます。") }
            if let registered = p.media.first(where:{ $0.path == m.path }) { m = registered }
            else {
                guard p.media(m.id) == nil else { throw StudioError("素材 ID が重複しています。") }
                m.name = take.person; m.bin = name; m.createdAt = take.began
                p.media.append(m)
            }
            if m.kind == .video {
                var c = Clip(content:.media(m.id),start:at,duration:length,name:take.person)
                if videos > 1 { c.cell = cells[picture.count]; c.fit = .fit }
                c.audio.isMuted = true
                picture.append(Track(kind:.video,name:take.person,clips:[c]))
            }
            for stream in 0..<take.tracks {
                let label = take.person + (take.tracks > 1 ? " A\(stream+1)" : "")
                var c = Clip(content:.media(m.id),start:at,duration:length,name:label)
                c.audio.role = .voice; c.audio.isMuted = take.muted; c.audio.patch.stream = stream
                sound.append(Track(kind:.audio,name:label,clips:[c]))
            }
            for (j,mark) in take.marks.enumerated() where mark.isFinite && mark >= 0 && mark < m.duration {
                p.markers.append(Marker(frame:at+min(length-1,p.frames(mark)),name:"\(take.person) ・ 合図 \(j+1)"))
            }
        }
        guard !sound.isEmpty || !picture.isEmpty else { throw StudioError("利用できる収録素材がありません。") }
        if picture.isEmpty { picture.append(Track(kind:.video,name:"メイン")) }
        p.tracks = picture + sound
        p.markers.sort { $0.frame < $1.frame }
        try p.checkSequenceLinks()
        project = p
        return seq
    }
}
