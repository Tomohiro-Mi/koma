import Foundation
import AVFoundation
import KomaCore

/// プラグインのない Mac でも同じ音で開けるよう、非破壊で処理結果を別素材にする。
public enum AudioBake {
    public static func source(_ p:Project,id:UUID,to file:URL,range:Range<Int>? = nil,
                              progress:@escaping @Sendable(Double)->Void = { _ in }) async throws {
        guard var c = p.clip(id),let m = p.mediaItem(for:c),m.hasAudio,c.isEnabled,!c.isReversed && !c.isFrozen else {
            throw StudioError("音のある動画または音声クリップを選んでください。")
        }
        guard !FileManager.default.fileExists(atPath:file.path) else { throw CocoaError(.fileWriteFileExists) }
        var single = Project(name:"Audio",settings:p.settings)
        single.media = [m];single.isMagnetic=false
        c.start=0;c.transition=nil;c.audio.isMuted=false;c.audio.ducksMusic=false
        c.audio.fadeIn=0;c.audio.fadeOut=0;c.audio.volume=1;c.audio.level=nil
        c.keyframes.removeValue(forKey:AnimProperty.volume.rawValue)
        single.tracks[2].clips = [c]
        let span = try await AudioDelivery.prepare(single,range)
        guard AudioDelivery.samples(span.duration) <= (Int(UInt32.max)-4096)/8 else { throw StudioError("3 時間以内に区間を分けてください。") }
        let staged = file.deletingLastPathComponent().appendingPathComponent(".input-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at:staged) }
        let project = single
        try await MediaWork.perform { flag in
            try AudioDelivery.write(CompositionBuilder.build(project),span,staged,flag,progress:progress)
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at:staged,to:file)
    }
    /// 出力が成功してから原音を消音。フェード、音量カーブ、役割とグループを新しい方に移す。
    public static func place(_ audio:MediaItem,in project:inout Project,original:UUID,includeTail:Bool = false) throws -> UUID {
        guard audio.kind == .audio,audio.hasAudio,let pos = project.locate(original),!project.tracks[pos.track].isLocked,
              let old = project.clip(original),project.mediaItem(for:old)?.hasAudio == true else { throw StudioError("元のクリップまたはトラックのロックを確認してください。") }
        let frames = project.frames(audio.duration)
        guard frames >= old.duration else { throw StudioError("処理後の音声が元の区間より短くなっています。") }
        var new = Clip(content:.media(audio.id),start:old.start,duration:includeTail ? frames : old.duration,name:audio.name)
        new.audio = old.audio; new.audio.voice = nil; new.audio.routing = nil;new.audio.isMuted = false
        new.keyframes[AnimProperty.volume.rawValue] = old.keyframes[AnimProperty.volume.rawValue]
        new.audio.ducksMusic = old.audio.ducksMusic
        new.groupID = old.groupID ?? UUID()
        let volume = project.tracks[pos.track].volume
        let lane = project.tracks.indices.first { idx in
            let t = project.tracks[idx]
            return t.kind == .audio && !t.isLocked && !t.isMuted && t.volume == volume && t.isFree(new.range)
        } ?? project.addTrack(.audio,name:"処理後の音")
        project.tracks[lane].volume = volume
        project.update(original) { $0.audio.isMuted = true;$0.groupID=new.groupID }
        if project.media(audio.id) == nil { project.media.append(audio) }
        return project.place(new,onTrack:lane)
    }
}

