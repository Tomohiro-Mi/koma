import SwiftUI
import KomaCore
import KomaRender

/// Each sheet owns its transient operation. Leaving the tool invalidates callbacks too.
@MainActor @Observable final class ToolTask {
    var status = ""
    var failure = ""
    private(set) var progress: Double?
    private(set) var working = false
    @ObservationIgnored private var task: Task<Void,Never>?
    private var generation = 0

    func cancel() {
        generation += 1
        task?.cancel(); task = nil
        if working { status = "中止しました。" }
        progress = nil; working = false
    }
    func run(_ message:String, _ action:@escaping @MainActor (@escaping @Sendable (Double)->Void) async throws -> String) {
        cancel()
        let run = generation
        working = true; progress = nil; status = message; failure = ""
        task = Task { [weak self] in
            guard let self else { return }
            defer { if run == generation { task = nil; working = false; progress = nil } }
            do {
                let result = try await action { [weak self] v in
                    Task { @MainActor in
                        guard let self, self.generation == run, self.working else { return }
                        self.progress = min(max(v,0),1)
                    }
                }
                if run == generation { status = result }
            } catch {
                if run == generation { status = ""; failure = error.localizedDescription }
            }
        }
    }
    func perform(_ action:() throws -> String) {
        guard !working else { return }
        do { status = try action(); failure = "" }
        catch { status = ""; failure = error.localizedDescription }
    }
}

struct ToolStatus: View {
    let job:ToolTask
    init(_ job:ToolTask) { self.job = job }
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            if job.working {
                HStack {
                    if let amount = job.progress {
                        ProgressView(value:amount).frame(maxWidth:165)
                        Text(amount,format:.percent.precision(.fractionLength(0))).monospacedDigit()
                    } else { ProgressView().controlSize(.small) }
                    Text(job.status).lineLimit(2)
                    Spacer()
                    Button("中止") { job.cancel() }.buttonStyle(QuietButton())
                }
            } else { ToolHint(job.failure.isEmpty ? job.status : job.failure,warning:!job.failure.isEmpty) }
        }.onDisappear { job.cancel() }
    }
}

struct ToolStill: View {
    let project:Project
    var frame:Int
    var pixels = 840
    var version = 0
    var stamp:ReviewStamp?
    @State private var image:CGImage?
    @State private var error = ""
    @State private var updating = false
    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(decorative:image,scale:1).resizable().scaledToFit()
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(Ink.warn).padding(8) }
            if updating && image == nil { ProgressView().controlSize(.small) }
        }
        .clipShape(RoundedRectangle(cornerRadius:6))
        .task(id:"\(frame)-\(project.id)-\(version)-\(pixels)") {
            do {
                updating = true; error = ""
                try await Task.sleep(for:.milliseconds(80))
                let scale = min(1,Double(pixels)/max(1,Double(max(project.settings.width,project.settings.height))))
                let size = CGSize(width:max(2,(project.settings.size.width*scale).rounded()),height:max(2,(project.settings.size.height*scale).rounded()))
                let f = frame.clamped(to:0...max(0,project.duration-1))
                let output = try await Exporter.still(project,frame:f,size:size,stamp:stamp)
                try Task.checkCancellation()
                image = output; updating = false
            } catch {
                if !Task.isCancelled { image = nil; self.error = error.localizedDescription; updating = false }
            }
        }
    }
}

struct ClipScrubber: View {
    let clip:Clip
    let fps:FrameRate
    @Binding var frame:Int
    var body: some View {
        HStack(spacing:6) {
            IconButton(symbol:"backward.frame.fill",name:"1 コマ前") { frame = max(clip.start,frame-1) }
            Slider(value:Binding(get:{Double(frame)},set:{frame = Int($0)}),in:Double(clip.start)...Double(max(clip.end-1,clip.start+1)),step:1).controlSize(.small).disabled(clip.duration < 2)
            IconButton(symbol:"forward.frame.fill",name:"1 コマ後") { frame = min(clip.end-1,frame+1) }
            Text(Timecode.smpte(frame,fps:fps)).font(.caption.monospacedDigit())
        }
    }
}

extension Editor {
    var visualTarget:Clip? {
        if let c = single,let l = project.locate(c.id),project.tracks[l.track].kind == .video { return c }
        guard selection.isEmpty else { return nil }
        return project.mainTrack?.clip(at:playhead)
    }
}

