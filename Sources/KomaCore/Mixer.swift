import Foundation

/// トラックをまたいで同じ役割の音をまとめる。ゲインは dB、時定数は秒。
public struct MixerSettings: Codable, Equatable, Sendable {
    /// Offline deliverable. Editing this routing never changes ordinary playback.
    public var submix: Submix?
    public var channels: [String: ChannelStrip] = [:]
    public var duckAmount = 0.72
    public var attack = 0.30
    public var release = 0.60
    public init() {}

    public subscript(role: AudioRole) -> ChannelStrip {
        get { channels[role.rawValue] ?? ChannelStrip() }
        set { channels[role.rawValue] = newValue == ChannelStrip() ? nil : newValue }
    }
    public func isAudible(_ role: AudioRole) -> Bool {
        !self[role].mute && (self[role].solo || !AudioRole.allCases.contains { self[$0].solo })
    }
    public func gain(_ role: AudioRole) -> Double {
        isAudible(role) ? pow(10, self[role].decibels.clamped(to: -60...12) / 20) : 0
    }
    public var lead: Double { attack.clamped(to: 0.01...3) }
    public var tail: Double { release.clamped(to: 0.01...5) }
}

/// 役割ごとの設定。同じストリップの音色を各入力に適用してから合流する。
public struct ChannelStrip: Codable, Equatable, Sendable {
    public var decibels = 0.0
    public var mute = false
    public var solo = false
    /// ステレオの左右バランス。-1 は左、+1 は右。
    public var balance = 0.0
    /// 低域・中域・高域のイコライザー。単位 dB。
    public var bass = 0.0, middle = 0.0, treble = 0.0
    public var threshold = -18.0, ratio = 1.0
    public var bypass = false
    public var automation: [MixPoint]?
    public var effects: SoundRack?
    public var speakers: SpeakerSend?
    public init() {}

    public var hasProcessing: Bool {
        !bypass && (balance != 0 || bass != 0 || middle != 0 || treble != 0 || ratio > 1 || rack.active || !keys.isEmpty)
    }
    public mutating func resetProcessing() {
        balance = 0; bass = 0; middle = 0; treble = 0; threshold = -18; ratio = 1; bypass = false; effects = nil
    }
}

public extension Project {
    var mix: MixerSettings {
        get { mixer ?? MixerSettings() }
        set { mixer = newValue == MixerSettings() ? nil : newValue }
    }
    /// 役割別書き出し・計測の候補。映像を隠していても撮影時の音は鳴る。
    var soundingRoles: [AudioRole] {
        let ids = Set(media.filter { $0.hasAudio && $0.kind != .photo }.map(\.id))
        var roles: Set<AudioRole> = []
        let settings = mix
        for t in tracks where !t.isMuted && t.volume > 0 {
            for c in t.clips where c.isEnabled && !c.audio.isMuted && c.audibleTime {
                guard let id = c.mediaID, ids.contains(id), settings.isAudible(c.audio.role),
                      c.audio.volume > 0 || c.hasKeyframes(.volume) else { continue }
                roles.insert(c.audio.role)
            }
        }
        return AudioRole.allCases.filter(roles.contains)
    }
}
