import AVFoundation
import Foundation
import Testing
@testable import KomaCore
@testable import KomaRender

@Suite(.serialized,.timeLimit(.minutes(2))) struct BusDeliveryTests {
    @Test func stereoSendsFilesAndHistory() async throws {
        var p = try await MixerTests().session("bus-matrix")
        p.mix.duckAmount = 0
        var recipe = Submix.starting
        recipe.buses[1].main = false
        let music = recipe.buses[1].key
        var secondary = Submix.Bus("返し / 1")
        secondary.inputs[music] = -6.020599913
        secondary.strip.balance = -1
        recipe.buses.append(secondary)
        let data = try recipe.archive()
        #expect(try Submix.read(data) == recipe)
        recipe.buses[0].inputs[secondary.key] = 0
        #expect(throws:StudioError.self) { try recipe.validate() }
        recipe.buses[0].inputs[secondary.key] = nil
        p.mix.submix = recipe
        #expect(try ProjectFile.decode(ProjectFile.encode(p)).mix.submix == recipe)
        let directory = TimelineTests.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let r = try await AudioDelivery.submix(p,desk:recipe,to:directory)
        #expect(r.frames == 144000 && r.history.count == 30 && r.files.count == 4)
        #expect(r.history[2].momentary == nil && r.history[3].momentary != nil)
        #expect(r.history[28].shortTerm == nil && r.history[29].shortTerm != nil)
        #expect(r.peak != nil && r.clipped == 0)
        #expect(try Data(contentsOf:directory.appendingPathComponent("Loudness.csv")) == r.csv)
        let file = try AVAudioFile(forReading:directory.appendingPathComponent("Master.wav"))
        #expect(file.length == 144000 && file.fileFormat.channelCount == 2)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:144000))
        try file.read(into:pcm)
        let channels = try #require(pcm.floatChannelData)
        func peak(_ i:Int,_ offset:Int)->Float {
            UnsafeBufferPointer(start:channels[i]+offset,count:12000).map(abs).max() ?? 0
        }
        #expect(abs(peak(0,10000)-0.125)<0.008)
        #expect(peak(1,10000)<0.002)
        // AAC can overshoot at individual peaks. Measure 300 full periods and
        // check every sample against the unmixed dialogue stem for leakage.
        let voice = try AVAudioFile(forReading:directory.appendingPathComponent(try #require(r.files.first)))
        let dry = try #require(AVAudioPCMBuffer(pcmFormat:voice.processingFormat,frameCapacity:144000))
        try voice.read(into:dry)
        try #require(pcm.frameLength >= 71000 && dry.frameLength >= 71000)
        let reference = try #require(dry.floatChannelData)
        var energy = 0.0, maxError:Float = 0
        for i in 59000..<71000 {
            let sample = channels[1][i]
            energy += Double(sample)*Double(sample)
            maxError = max(maxError,abs(sample-reference[1][i]))
        }
        #expect(abs(sqrt(2*energy/12000)-0.25)<0.008)
        #expect(maxError<0.000001)
        let normal = try await AudioDelivery.submix(p)
        let measured = try await AudioDelivery.measure(p)
        #expect(abs((normal.lufs ?? 0)-(measured.lufs ?? -99))<0.02)
        do { _ = try await AudioDelivery.submix(p,to:directory);Issue.record("overwrite") } catch {}
    }
    @Test func fieldsSubCapAndChapters() throws {
        var m = MediaItem(kind:.video,path:"/a.mov",name:"A",duration:2)
        var log = MediaLog()
        log.columns = ["天気":"晴れ","A,B":"=1+1","キーワード":"1\n2"]
        m.log = log
        let csv = try MediaTable.csv([m])
        var p = TimelineTests.project([m]);p.media[0].log = nil
        try MediaTable.apply(csv,to:&p)
        #expect(p.media[0].log == log && p.media[0].matches("天気=晴れ"))
        let cues = [SubtitleCue(start:1,end:2,text:"日付\n練習"),SubtitleCue(start:62,end:67,text:"次の場面。")]
        let bytes = try SubCap.write(cues,fps:25,origin:90000)
        #expect(try SubCap.read(bytes,fps:25,origin:90000) == cues)
        #expect(throws:StudioError.self) { try SubCap.read(bytes,fps:25,origin:200000) }
        #expect(throws:StudioError.self) { try SubCap.write([cues[0],cues[0]],fps:25) }
        let notes = ChapterNotes(cues,fps:25)
        #expect(notes.markers.map(\.frame) == [0,1550])
        #expect(notes.notes(full:false).contains("01:02 次の場面"))
    }
}
