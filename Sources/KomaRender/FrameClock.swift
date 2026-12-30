import CoreMedia
import KomaCore

public extension FrameRate {
    /// タイムライン先頭から frame 番目のコマの開始時刻。NTSC 系も端数なしで表す。
    func time(_ frame: Int) -> CMTime { CMTime(value: Int64(frame) * Int64(tick), timescale: CMTimeScale(timescale)) }
}
