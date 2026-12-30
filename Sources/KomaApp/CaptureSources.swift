import Foundation
import AVFoundation
import ScreenCaptureKit
import KomaCore
import KomaRender

enum StudioCaptureMode: String, CaseIterable, Identifiable {
    case screen = "画面・ウインドウ", camera = "カメラ", both = "画面 ＋ カメラ"
    var id: String { rawValue }
    var hasScreen: Bool { self != .camera }
    var hasCamera: Bool { self != .screen }
}
struct CaptureSource: Identifiable {
    let id: String
    let label: String
    let filter: SCContentFilter
    static func list() async throws -> [Self] {
        let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        var choices = content.displays.enumerated().map { i,d in
            Self(id:"d\(d.displayID)",label:"画面 \(i+1) ・ \(d.width)×\(d.height) pt（Koma を除外）",
                 filter:SCContentFilter(display:d,excludingApplications:own,exceptingWindows:[]))
        }
        for w in content.windows where w.isOnScreen && w.windowLayer == 0 && w.frame.width > 64 && w.frame.height > 64 {
            guard let owner = w.owningApplication, !own.contains(where:{ $0.processID == owner.processID }) else { continue }
            let label = (w.title ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            choices.append(Self(id:"w\(w.windowID)",label:owner.applicationName + (label.isEmpty ? "" : " ・ "+String(label.prefix(100))),
                                filter:SCContentFilter(desktopIndependentWindow:w)))
        }
        return choices
    }
}

struct CaptureChoice {
    var mode = StudioCaptureMode.screen
    var camera = ""
    var microphone = ""
    var withMic = false
    var withSystem = true
    var cursor = true
    var clicks = false
    var fps = 30
    var edge = 1920
    var delay = 3
    var person = ""
    var source: CaptureSource?
    var folder: URL?
    static func devices(_ video:Bool) -> [(id:String,label:String)] {
        let types: [AVCaptureDevice.DeviceType] = video ? [.builtInWideAngleCamera,.external,.continuityCamera] : [.microphone,.external]
        return AVCaptureDevice.DiscoverySession(deviceTypes:types,mediaType:video ? .video : .audio,position:.unspecified).devices.map {
            ($0.uniqueID,$0.localizedName)
        }
    }
    func permission() async throws {
        for media in [AVMediaType.video,.audio] where media == .video ? mode.hasCamera : withMic {
            let title = media == .video ? "カメラ" : "マイク"
            if AVCaptureDevice.authorizationStatus(for:media) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for:media)
            }
            guard AVCaptureDevice.authorizationStatus(for:media) == .authorized else {
                throw StudioError("「システム設定」→「プライバシーとセキュリティ」で \(title) の使用を許可してください。")
            }
        }
    }
}

enum RecordingEvent: Sendable {
    case started(Date)
    case completed(String?)
}

final class RecordedOutput: NSObject, AVCaptureFileOutputRecordingDelegate, SCRecordingOutputDelegate, SCStreamDelegate, @unchecked Sendable {
    private let receive: @Sendable (RecordingEvent)->Void
    init(_ receive:@escaping @Sendable (RecordingEvent)->Void) { self.receive = receive }
    func fileOutput(_ output:AVCaptureFileOutput,didStartRecordingTo fileURL:URL,from connections:[AVCaptureConnection]) {
        receive(.started(Date()))
    }
    func fileOutput(_ output:AVCaptureFileOutput,didFinishRecordingTo outputFileURL:URL,from connections:[AVCaptureConnection],error:Error?) {
        let saved = (error as? NSError)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false
        receive(.completed(saved ? nil : error?.localizedDescription))
    }
    func recordingOutputDidStartRecording(_ recordingOutput:SCRecordingOutput) { receive(.started(Date())) }
    func recordingOutputDidFinishRecording(_ recordingOutput:SCRecordingOutput) { receive(.completed(nil)) }
    func recordingOutput(_ recordingOutput:SCRecordingOutput,didFailWithError error:Error) { receive(.completed(error.localizedDescription)) }
    func stream(_ stream:SCStream,didStopWithError error:Error) { receive(.completed(error.localizedDescription)) }
}

final class CameraSource: @unchecked Sendable {
    private let queue = DispatchQueue(label:"Koma.CameraInput",qos:.userInitiated)
    private let session = AVCaptureSession()
    private let movie = AVCaptureMovieFileOutput()
    private let delegate: RecordedOutput
    init(_ delegate: RecordedOutput) { self.delegate = delegate }
    func start(_ choice:CaptureChoice,to file:URL) async throws {
        try await withCheckedThrowingContinuation { (reply:CheckedContinuation<Void,Error>) in
            queue.async { [self] in
                do {
                    try configure(choice)
                    session.startRunning()
                    guard session.isRunning else { throw StudioError("カメラ収録を開始できませんでした。") }
                    movie.startRecording(to:file,recordingDelegate:delegate)
                    reply.resume()
                } catch {
                    if session.isRunning { session.stopRunning() }
                    reply.resume(throwing:error)
                }
            }
        }
    }
    private func configure(_ choice:CaptureChoice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        let preset: AVCaptureSession.Preset = choice.edge > 1920 ? .hd4K3840x2160 : choice.edge >= 1920 ? .hd1920x1080 : .hd1280x720
        func attach(_ uid:String,media:AVMediaType) throws {
            let device = uid.isEmpty ? AVCaptureDevice.default(for:media) : AVCaptureDevice(uniqueID:uid)
            guard let device,device.hasMediaType(media) else { throw StudioError(media == .video ? "指定したカメラがありません。" : "指定したマイクがありません。") }
            let feed = try AVCaptureDeviceInput(device:device)
            guard session.canAddInput(feed) else { throw StudioError("入力を利用できません。他のアプリの使用状況を確認してください。") }
            session.addInput(feed)
        }
        try attach(choice.camera,media:.video)
        if choice.withMic { try attach(choice.microphone,media:.audio) }
        if session.canSetSessionPreset(preset) { session.sessionPreset = preset }
        else if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        guard session.canAddOutput(movie) else { throw StudioError("録画ファイルを設定できません。") }
        session.addOutput(movie)
        movie.movieFragmentInterval = CMTime(value:5,timescale:1)
        movie.minFreeDiskSpaceLimit = 256*1024*1024
    }
    func stop() {
        queue.async { [self] in
            if movie.isRecording { movie.stopRecording() }
            else if session.isRunning { session.stopRunning() }
        }
    }
    func close() {
        queue.async { [self] in
            if movie.isRecording { movie.stopRecording() }
            if session.isRunning { session.stopRunning() }
        }
    }
}

@MainActor final class ScreenSource {
    private let stream: SCStream
    private let recording: SCRecordingOutput
    private let delegate: RecordedOutput
    static var suffix: String {
        SCRecordingOutputConfiguration().availableOutputFileTypes.contains(.mov) ? "mov" : "mp4"
    }
    init(_ choice: CaptureChoice, file: URL, listener: RecordedOutput) throws {
        guard let source = choice.source else { throw StudioError("収録する画面を選んでください。") }
        delegate = listener
        let filter = source.filter
        let bounds = filter.contentRect.size
        let factor = min(Double(filter.pointPixelScale), Double(choice.edge)/max(1,max(bounds.width,bounds.height)))
        let config = SCStreamConfiguration()
        config.width = max(2,Int(bounds.width*factor/2)*2); config.height = max(2,Int(bounds.height*factor/2)*2)
        config.minimumFrameInterval = CMTime(value:1,timescale:Int32(choice.fps))
        config.showsCursor = choice.cursor; config.showMouseClicks = choice.cursor && choice.clicks
        config.capturesAudio = choice.withSystem; config.excludesCurrentProcessAudio = true
        config.captureMicrophone = choice.withMic && !choice.mode.hasCamera
        if config.captureMicrophone && !choice.microphone.isEmpty { config.microphoneCaptureDeviceID = choice.microphone }
        config.sampleRate = 48_000; config.channelCount = 2
        let output = SCRecordingOutputConfiguration()
        output.outputURL = file
        if output.availableVideoCodecTypes.contains(.h264) { output.videoCodecType = .h264 }
        let type:AVFileType = file.pathExtension == "mov" ? .mov : .mp4
        guard output.availableOutputFileTypes.contains(type) else { throw StudioError("画面収録に対応した出力形式がありません。") }
        output.outputFileType = type
        if #available(macOS 27.0,*) { output.mixesAudioWithMicrophone = false }
        recording = SCRecordingOutput(configuration:output,delegate:listener)
        stream = SCStream(filter:filter,configuration:config,delegate:listener)
        try stream.addRecordingOutput(recording)
    }
    func start() async throws { try await stream.startCapture() }
    func stop() async throws { try await stream.stopCapture() }
}
