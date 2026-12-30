import SwiftUI
import KomaCore
import KomaRender

/// A monitor for one layer or one branch of a composite. Coordinates returned
/// to the sampler refer to the normalized top-left corner of the image.
struct ViewerDrag {
    let start,point:CGPoint
    let size:CGSize
    let began,ended:Bool
    let flags:NSEvent.ModifierFlags
    let pressure,time:Double
}

struct LayerViewer:View {
    var project:Project
    var id:UUID?
    var frame:Int
    var version:Int
    var pick:((CGImage,CGRect)->Void)?
    var contour:Binding<Contour>?
    @Binding var zoom:Double
    var overlay:((CGSize)->AnyView)?
    var drag:((ViewerDrag)->Void)?
    var panKey:NSEvent.ModifierFlags = .option
    var frozen:Data?
    @State private var drawing = false
    @State private var position = CGPoint(x:0.5,y:0.5)
    @State private var pan:CGPoint?
    @State private var image:CGImage?
    @State private var busy = false
    @State private var failure = ""
    @State private var selection:CGRect?
    private var trigger:String { "\(project.id)-\(id?.uuidString ?? "")-\(version)-\(frame)-\(zoom)" }
    var body:some View {
        GeometryReader { g in
            ZStack {
                Color.black
                if let image {
                    let a = CGSize(width:image.width,height:image.height)
                    let z = min(g.size.width/a.width,g.size.height/a.height)*zoom
                    let w = z*a.width,h = z*a.height
                    let x = g.size.width*0.5-position.x*w,y = g.size.height*0.5-position.y*h
                    let rect = CGRect(x:x,y:y,width:w,height:h)
                    Image(decorative:image,scale:1).resizable().interpolation(zoom > 2 ? .none:.high)
                        .frame(width:w,height:h).position(x:rect.midX,y:rect.midY)
                    if let overlay {
                        overlay(rect.size).frame(width:w,height:h).position(x:rect.midX,y:rect.midY).allowsHitTesting(false)
                    }
                    if let mark = selection {
                        Rectangle().stroke(.black.opacity(0.8),lineWidth:3)
                            .overlay(Rectangle().stroke(Ink.mark,lineWidth:1))
                            .frame(width:mark.width,height:mark.height).position(x:mark.midX,y:mark.midY)
                    }
                    if let contour {
                        ContourHandles(shape:contour).frame(width:w,height:h).position(x:rect.midX,y:rect.midY)
                    } else { Color.clear.contentShape(Rectangle()).gesture(gesture(image,rect:rect)) }
                }
                if busy && image == nil { ProgressView().controlSize(.small) }
                if !failure.isEmpty { Text(failure).font(.caption).foregroundStyle(Ink.warn).padding(8).background(.black.opacity(0.7)) }
            }.frame(width:g.size.width,height:g.size.height).clipShape(RoundedRectangle(cornerRadius:6))
        }
        .onChange(of:zoom) { if zoom == 1 { position = CGPoint(x:0.5,y:0.5) } else { move(position) } }
        .task(id:trigger) {
            busy = true;failure = "";selection = nil
            do {
                try await Task.sleep(for:.milliseconds(65))
                if let frozen,let src = CGImageSourceCreateWithData(frozen as CFData,nil),
                   let still = CGImageSourceCreateThumbnailAtIndex(src,0,[
                    kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:2560] as CFDictionary) {
                    image = still;busy = false;return
                }
                let full = project.settings.size
                let ratio = min(1, min(4096,960*zoom)/max(full.width,full.height))
                let size = CGSize(width:max(2,(full.width*ratio/2).rounded()*2),height:max(2,(full.height*ratio/2).rounded()*2))
                let next = try await Exporter.still(project,frame:frame,size:size,isolate:id)
                try Task.checkCancellation();image = next;busy = false
            } catch { if !Task.isCancelled { busy = false;failure = error.localizedDescription } }
        }
    }
    private func gesture(_ image:CGImage,rect:CGRect) -> some Gesture {
        func send(_ e:DragGesture.Value,ended:Bool) {
            func unit(_ p:CGPoint) -> CGPoint { CGPoint(x:(p.x-rect.minX)/rect.width,y:(p.y-rect.minY)/rect.height) }
            let flags = NSEvent.modifierFlags
            let event = NSApp.currentEvent
            let pressure = event.map { $0.subtype == .tabletPoint ? Double($0.pressure):1 } ?? 1
            drag?(ViewerDrag(start:unit(e.startLocation),point:unit(e.location),size:rect.size,began:!drawing,ended:ended,
                             flags:flags,pressure:pressure,time:event?.timestamp ?? ProcessInfo.processInfo.systemUptime))
            drawing = !ended
        }
        return DragGesture(minimumDistance:0).onChanged { e in
            if drawing || (drag != nil && pan == nil && !NSEvent.modifierFlags.contains(panKey)) {
                if rect.insetBy(dx:-10,dy:-10).contains(e.startLocation) || drawing { send(e,ended:false) }
            } else if pan != nil || pick == nil || NSEvent.modifierFlags.contains(panKey) {
                let base = pan ?? position;pan = base
                move(CGPoint(x:base.x-e.translation.width/rect.width,y:base.y-e.translation.height/rect.height))
            } else if !busy {
                selection = CGRect(origin:e.startLocation,size:e.translation).standardized
            }
        }.onEnded { e in
            defer { pan = nil;selection = nil }
            if drawing { send(e,ended:true);return }
            guard pan == nil,!busy,let pick,rect.contains(e.startLocation) else { return }
            let raw = CGRect(origin:e.startLocation,size:e.translation).standardized
            let region = CGRect(x:(raw.minX-rect.minX)/rect.width,y:(raw.minY-rect.minY)/rect.height,
                                width:max(0.00001,raw.width/rect.width),height:max(0.00001,raw.height/rect.height))
            pick(image,region)
        }
    }
    private func move(_ p:CGPoint) {
        let v = min(0.5,0.5/zoom)
        position = CGPoint(x:p.x.clamped(to:v...(1-v)),y:p.y.clamped(to:v...(1-v)))
    }
}

struct LayerChoice:Identifiable {
    let id:UUID
    let name:String
    let ranges:[Range<Int>]
    static func choices(_ p:Project,for c:Clip) -> [Self] {
        var names = [UUID:String](),segments = [UUID:[Range<Int>]](),order = [UUID]()
        for t in p.videoTracks where !t.isHidden {
            for other in t.clips where other.layerKey != c.layerKey && other.isEnabled && other.range.overlaps(c.range) {
                if case .adjustment = other.content { continue }
                let key = other.layerKey
                if names[key] == nil {
                    let tc = Timecode.smpte(other.start,fps:p.fps)
                    names[key] = t.name+" › "+(other.name.isEmpty ? tc:other.name+"　"+tc)
                    order.append(key)
                }
                segments[key,default:[]].append(other.range)
            }
        }
        return order.map { .init(id:$0,name:names[$0] ?? "",ranges:segments[$0] ?? []) }
    }
}

struct LayerPicker:View {
    let label:String
    @Binding var value:UUID?
    let choices:[LayerChoice]
    var empty = "なし"
    var body:some View {
        Picker(label,selection:$value) {
            Text(empty).tag(Optional<UUID>.none)
            if let value,!choices.contains(where:{ $0.id == value }) {
                Text("参照先がありません").tag(Optional(value))
            }
            ForEach(choices) { Text($0.name).tag(Optional($0.id)) }
        }.lineLimit(1)
    }
}
