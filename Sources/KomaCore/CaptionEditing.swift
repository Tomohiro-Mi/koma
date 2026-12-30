import Foundation

public extension Project {
    func captionClips(_ id:UUID) -> [Clip] {
        (tracks.first { $0.id == id }?.clips.filter(\.isCaption) ?? []).sorted { $0.start < $1.start }
    }
    /// 字幕以外の画像が混ざったトラックは隠さない。
    mutating func showCaptions(only id:UUID?) throws {
        let indexes = tracks.indices.filter { tracks[$0].clips.contains(where:\.isCaption) }
        if let id, !indexes.contains(where: { tracks[$0].id == id }) { throw StudioError("字幕トラックが見つかりません。") }
        let changed = indexes.filter { tracks[$0].isHidden != (tracks[$0].id != id) }
        guard !changed.contains(where: { tracks[$0].isLocked || tracks[$0].clips.contains(where:{ !$0.isCaption }) }) else {
            throw StudioError("ロック中のトラックや映像と字幕が混在するトラックは、一括で切り替えられません。")
        }
        for t in changed { tracks[t].isHidden = tracks[t].id != id }
    }
    mutating func styleCaptions(on id:UUID,preset:String,language:String,shift:Int = 0) throws {
        guard let i = tracks.firstIndex(where: { $0.id == id }), !tracks[i].isLocked else { throw StudioError("字幕トラックのロックを解除してください。") }
        let targets = tracks[i].clips.filter(\.isCaption)
        guard !targets.isEmpty, abs(Double(shift)) <= 1_000_000,
              targets.allSatisfy({ c in
                  c.start+shift >= 0 && c.end+shift <= Int(Int32.max) &&
                  !tracks[i].clips.contains { !$0.isCaption && $0.range.overlaps((c.start+shift)..<(c.end+shift)) }
              }) else { throw StudioError("先頭より前、または他のクリップと重なる位置には移動できません。") }
        for k in tracks[i].clips.indices where tracks[i].clips[k].isCaption {
            if !preset.isEmpty, let title = tracks[i].clips[k].title {
                tracks[i].clips[k].content = .title(TitlePresets.spec(preset,title.texts))
            }
            tracks[i].clips[k].start += shift
        }
        tracks[i].captionLanguage = language
    }
    mutating func editCaption(id:UUID, text:String, speaker:String, start:Int, end:Int) throws {
        guard let t = tracks.firstIndex(where: { $0.clips.contains { $0.id == id && $0.isCaption } }),
              let i = tracks[t].clips.firstIndex(where: { $0.id == id }), !tracks[t].isLocked, var title = tracks[t].clips[i].title else {
            throw StudioError("編集可能な字幕を選んでください。")
        }
        guard start >= 0, end > start, end <= Int(Int32.max), tracks[t].isFree(start..<end,ignoring:[id]) else {
            throw StudioError("前後の字幕と重ならない開始・終了時刻にしてください。")
        }
        let s = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !s.isEmpty else { throw StudioError("空の字幕は保存できません。") }
        title.texts = [s]
        tracks[t].clips[i].content = .title(title); tracks[t].clips[i].name = s
        tracks[t].clips[i].speaker = speaker.isEmpty ? nil : speaker
        tracks[t].clips[i].start = start; tracks[t].clips[i].duration = end-start
        tracks[t].clips.sort { $0.start < $1.start }
    }
    mutating func splitCaption(_ id:UUID,frame:Int,character:Int) throws {
        guard let c = clip(id), c.isCaption, c.start < frame && frame < c.end, let value = c.title?.texts.first,
              character > 0,character < value.count else { throw StudioError("文字と時刻の途中に切れ目を指定してください。") }
        var copy = self
        guard let right = copy.split(id,at:frame) else { throw StudioError("字幕を分けられませんでした。") }
        try copy.editCaption(id:id,text:String(value.prefix(character)),speaker:c.speaker ?? "",start:c.start,end:frame)
        try copy.editCaption(id:right,text:String(value.dropFirst(character)),speaker:c.speaker ?? "",start:frame,end:c.end)
        self = copy
    }
    mutating func joinCaption(_ id:UUID) throws {
        guard let t = tracks.firstIndex(where: { $0.clips.contains { $0.id == id && $0.isCaption } }), !tracks[t].isLocked else { throw StudioError("字幕を選んでください。") }
        let list = captionClips(tracks[t].id)
        guard let i = list.firstIndex(where: { $0.id == id }),list.indices.contains(i+1) else { throw StudioError("次の字幕がありません。") }
        let a = list[i], b = list[i+1]
        guard a.speaker == b.speaker else { throw StudioError("話者が違う字幕です。話者を確認してください。") }
        var copy = self
        copy.tracks[t].clips.removeAll { $0.id == b.id }
        let text = [a,b].compactMap { $0.title?.texts.first }.joined(separator:"\n")
        try copy.editCaption(id:id,text:text,speaker:a.speaker ?? "",start:a.start,end:b.end)
        self = copy
    }
    mutating func duplicateCaptions(on id:UUID,language:String,translations:[String]) throws -> UUID {
        guard let t = tracks.first(where:{ $0.id == id }) else { throw StudioError("元の字幕がありません。") }
        var items = captionClips(id)
        guard !items.isEmpty, translations.count == items.count, translations.allSatisfy({ !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) else {
            throw StudioError("翻訳結果が不足しています。元の字幕は変更していません。")
        }
        for i in items.indices {
            items[i].id = UUID(); items[i].groupID = nil; items[i].name = translations[i]
            if var title = items[i].title { title.texts = [translations[i]]; items[i].content = .title(title) }
        }
        let i = addTrack(.video,name:"字幕・" + language)
        tracks[i].clips = items; tracks[i].captionLanguage = language
        if t.isLocked || t.clips.contains(where:{ !$0.isCaption }) { tracks[i].isHidden = true }
        else if let k = tracks.firstIndex(where: { $0.id == id }) { tracks[k].isHidden = true }
        return tracks[i].id
    }
}
