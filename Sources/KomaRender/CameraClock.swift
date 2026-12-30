import AVFoundation
import KomaCore

public extension CameraSync {
    /// QuickTime tmcd stores the initial absolute frame count in big endian.
    /// Offset from file start matters for tracks beginning after the video.
    static func clock(_ item: MediaItem) async -> Double? {
        guard let media = await AssetStore.shared.load(item.path),
              let track = try? await media.asset.loadTracks(withMediaType: .timecode).first else { return nil }
        let t = TimecodeSource(entry:media, track:track)
        return try? await MediaWork.perform { _ -> Double? in
            let reader = try AVAssetReader(asset:t.entry.asset)
            let output = AVAssetReaderTrackOutput(track:t.track,outputSettings:nil)
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            guard reader.startReading() else { return nil }
            defer { reader.cancelReading() }
            var first: CMSampleBuffer?
            while let next = output.copyNextSampleBuffer() {
                if CMSampleBufferGetNumSamples(next) > 0 { first = next; break }
            }
            guard let sample = first,
                  let desc = CMSampleBufferGetFormatDescription(sample),
                  let data = CMSampleBufferGetDataBuffer(sample) else { return nil }
            let count: Int
            switch CMFormatDescriptionGetMediaSubType(desc) {
            case kCMTimeCodeFormatType_TimeCode32: count = 4
            case kCMTimeCodeFormatType_TimeCode64: count = 8
            default: return nil
            }
            var bytes = [UInt8](repeating:0,count:count)
            guard CMBlockBufferCopyDataBytes(data,atOffset:0,dataLength:count,destination:&bytes) == kCMBlockBufferNoErr else { return nil }
            let raw = bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let frames = count == 4 ? Double(Int32(bitPattern:UInt32(raw))) : Double(Int64(bitPattern:raw))
            let frame = CMTimeCodeFormatDescriptionGetFrameDuration(desc).seconds
            let start = frames * frame - CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard start.isFinite, frame > 0, abs(start) <= 172800 else { return nil }
            return start
        }
    }

    private struct TimecodeSource: @unchecked Sendable {
        let entry: AssetStore.Entry
        let track: AVAssetTrack
    }
}
