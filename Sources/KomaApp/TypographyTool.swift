import AppKit
import KomaCore
import KomaRender
import SwiftUI

struct TypographyTool:View {
    enum Pane:String,CaseIterable { case motion = "動作",effect = "変形・色",style = "部分書式" }
    @Environment(Editor.self) private var editor
    @Environment(ToolDraft.self) private var draft
    @Environment(\.dismiss) private var dismiss
    @State private var job = ToolTask()
    @State private var clip:Clip?
    @State private var initial:Clip?
    @State private var textID:UUID?
    @State private var motionID:UUID?
    @State private var spanID:UUID?
    @State private var page = Pane.motion
    @State private var frame = 0
    @State private var revision = 0
    @State private var solo = false
    @State private var length = 5
    private var p:Project { editor.project }
    private var adding:Bool { clip.map { p.locate($0.id) == nil } ?? false }
    private var rows:[TitleElement] { clip?.title?.elements.filter { $0.kind == .text } ?? [] }
    private func type(_ c:Clip) -> Binding<TitleElement> {
        let fallback = rows.first(where:{ $0.id == textID }) ?? rows.first ?? TitleElement(kind:.text)
        return Binding(get:{ rows.first { $0.id == fallback.id } ?? fallback },set:{ item in
            guard let k = clip?.title?.elements.firstIndex(where:{ $0.id == fallback.id }) else { return }
            clip?.title?.elements[k] = item
        })
    }
    private func animation(_ e:Binding<TitleElement>,_ a:GlyphAnimation) -> Binding<GlyphAnimation> {
        Binding(get:{e.wrappedValue.animators.first(where:{ $0.id == a.id }) ?? a},set:{ v in
            guard let j = e.wrappedValue.animators.firstIndex(where:{ $0.id == a.id }) else { return }
            e.wrappedValue.animators[j] = v
        })
    }
    private func project(_ c:Clip) -> Project {
        var project = p
        if adding { project.place(c,onTrack:nil) }
        else { project.update(c.id) { $0 = c } }
        return project
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            if let c = clip {
                let e = type(c)
                HStack {
                    Picker("文字",selection:Binding(get:{e.wrappedValue.id},set:{ id in
                        textID = id;spanID = nil;motionID = nil
                    })) {
                        ForEach(Array(rows.enumerated()),id:\.element.id) { i,row in
                            Text("\(i+1)　\(row.text.prefix(22))").tag(row.id)
                        }
                    }.labelsHidden()
                    Spacer()
                    Picker("操作",selection:$page) {
                        ForEach(Pane.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width:270)
                }
                HStack(alignment:.top,spacing:14) {
                    VStack(alignment:.leading,spacing:10) {
                        ZStack {
                            Color.black
                            if solo,let t = c.title {
                                let scale = 680.0/Double(max(p.settings.width,p.settings.height))
                                let size = CGSize(width:round(p.settings.size.width*scale),height:round(p.settings.size.height*scale))
                                let duration = Double(c.duration)/Double(p.fps)
                                LiveTile(key:"type/\(t.hashValue)/\(size)/\(duration)",size:size,still:0.5,length:duration,fps:24) {
                                    PreviewRenderer.title(t,time:$0,duration:duration,size:size)
                                }
                            } else { DraftPreview(project:project(c),frame:frame,pixels:780,version:revision,range:c.range) }
                        }.frame(minHeight:160,maxHeight:247).clipShape(RoundedRectangle(cornerRadius:7))
                        if !solo { ClipScrubber(clip:c,fps:p.fps,frame:$frame) }
                        else { ToolHint("見本にマウスを置くと文字だけを繰り返します。実際の背景・拍・経路は見本をオフにして確認します。") }
                        HStack {
                            Toggle("文字だけの見本",isOn:$solo)
                            Spacer()
                            if adding {
                                Stepper("\(length) 秒",value:$length,in:1...3600).onChange(of:length) {
                                    clip?.duration = length*p.fps;frame = min(frame,c.start+length*p.fps-1)
                                }
                            }
                        }
                        ToolBlock("") {
                            TextField("文字を入力",text:e.text,axis:.vertical).lineLimit(1...3).font(.system(size:15))
                            HStack {
                                FontMenu(value:e.font)
                                Toggle("縦書き",isOn:e.isVertical).fixedSize()
                            }
                            StudioSlider("サイズ",e.size,0.01...0.9,step:0.005)
                        }
                        Spacer(minLength:0)
                    }.frame(maxWidth:.infinity)
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            if page == .style { TypeSpanPanel(element:e,selection:$spanID) }
                            else {
                                stack(e)
                                if let a = e.wrappedValue.animators.first(where:{ $0.id == motionID }) ?? e.wrappedValue.animators.first {
                                    let b = animation(e,a)
                                    let t = c.designTime(Double(frame-c.start),fps:p.fps)
                                    if page == .motion { GlyphTimingPanel(animation:b,seconds:t,frames:c.duration,fps:p.fps) }
                                    else { GlyphStylePanel(animation:b,font:e.wrappedValue.font) }
                                }
                            }
                        }
                    }.frame(width:294)
                }
                HStack {
                    ToolStatus(job)
                    Spacer()
                    Button("元に戻す") { clip = initial;motionID = nil;spanID = nil;length = 5 }.buttonStyle(QuietButton())
                    Button(adding ? "題字を追加":"題字を更新") { save(c) }.buttonStyle(MarkButton())
                }
            }
        }.onAppear { load() }
        .onChange(of:clip) {
            revision += 1
            draft.label = "文字の設定";draft.dirty = initial != nil && initial != clip
        }
    }

    private func stack(_ element:Binding<TitleElement>) -> some View {
        let animations = element.wrappedValue.animators
        let current = animations.firstIndex(where:{ $0.id == motionID }) ?? 0
        return ToolBlock("文字の動作") {
            HStack {
                if animations.isEmpty { Text("動作を選んで追加").foregroundStyle(Ink.dim) }
                else {
                    Picker("動作",selection:Binding(get:{ animations[current].id },set:{ motionID = $0 })) {
                        ForEach(Array(animations.enumerated()),id:\.element.id) { i,a in
                            Text("\(i+1)　\(a.name)").tag(a.id)
                        }
                    }.labelsHidden()
                }
                Spacer(minLength:0)
                Menu("追加") {
                    ForEach(GlyphAnimation.Preset.allCases,id:\.self) { preset in
                        Button(preset.rawValue) {
                            var rule = preset.animation
                            if preset == .weight {
                                if let axis = VariableType.axes(element.wrappedValue.font).first {
                                    rule.axis = axis;rule.axisValue = axis.base == axis.upper ? axis.lower:axis.upper
                                }
                                page = .effect
                            }
                            element.wrappedValue.animators.append(rule);motionID = rule.id
                        }
                    }
                }.fixedSize().disabled(animations.count >= 32)
            }
            if !animations.isEmpty {
                let a = animation(element,animations[current])
                HStack {
                    Toggle("有効",isOn:a.enabled).fixedSize()
                    TextField("名前",text:a.name)
                    IconButton(symbol:"arrow.up",name:"先に適用",isEnabled:current > 0) {
                        var items = animations;items.swapAt(current,current-1);motionID = animations[current].id;element.wrappedValue.animators = items
                    }
                    IconButton(symbol:"arrow.down",name:"後に適用",isEnabled:current+1 < animations.count) {
                        var items = animations;items.swapAt(current,current+1);motionID = animations[current].id;element.wrappedValue.animators = items
                    }
                    IconButton(symbol:"trash",name:"動作を外す") {
                        element.wrappedValue.animators = animations.filter { $0.id != animations[current].id };motionID = nil
                    }
                }
            } else { ToolHint("複数の動作を重ねられます。範囲とタイミングを決めてから「変形・色」で動きの大きさを調整します。") }
        }
    }
    private func load() {
        guard clip == nil else { return }
        let c:Clip
        if let existing = editor.visualTarget,existing.title?.elements.contains(where:{ $0.kind == .text }) == true {
            c = existing
        } else {
            let e = TitleElement.text("ここにタイトル",font:"HiraginoSans-W7",size:0.12)
            c = Clip(content:.title(TitleSpec(elements:[e])),start:editor.playhead,duration:length*p.fps,name:"題字")
        }
        initial = c;clip = c;textID = c.title?.elements.first(where:{ $0.kind == .text })?.id
        frame = editor.playhead.clamped(to:c.start...(c.end-1))
    }
    private func save(_ c:Clip) {
        job.perform {
            guard let title = c.title,!title.texts.allSatisfy({ $0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) else { throw StudioError("題字を入力してください。") }
            for e in title.elements { try e.validateTypography() }
            let new = adding
            try editor.apply("文字の動作と書式") { copy in
                if new { copy.place(c,onTrack:nil) }
                else {
                    guard let loc = copy.locate(c.id),!copy.tracks[loc.track].isLocked else { throw StudioError("題字トラックのロックを解除してください。") }
                    copy.update(c.id) { $0.title = title }
                }
            }
            editor.selection = [c.id];editor.playback.seek(frame);draft.dirty = false;dismiss();return ""
        }
    }
}
