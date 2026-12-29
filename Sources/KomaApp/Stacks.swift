import KomaCore
import KomaRender
import SwiftUI

extension Editor {
    /// 似た写真を1組にまとめ、棚には代表だけを出す
    func groupSimilar(quietly: Bool = false) {
        let photos = project.media.filter { $0.kind == .photo && !$0.isMissing }
        guard photos.count > 1, busy == nil || quietly else { return }
        Task {
            if !quietly { busy = ("似た写真を探しています", 0) }
            let traits = await PhotoSense.traits(photos) { n in Task { @MainActor in if !quietly, self.busy != nil { self.busy?.progress = Double(n) / Double(photos.count) } } }
            if !quietly { busy = nil }
            guard isOpen, !narrator.isBusy else { return }
            var found = 0
            edit("似た写真をまとめる") { found = PhotoStacks.apply(&$0.media, traits) }
            if !quietly { toast = found == 0 ? "似た写真は見つかりませんでした" : "似た写真を \(found) 組にまとめ、よく撮れた 1 枚だけを出しました。重なった印を押すと選び直せます" }
        }
    }
}

/// 棚の上に出す、似た写真の状態
struct StackRow: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        let photos = editor.project.media.filter { $0.kind == .photo }
        if photos.count > 1 {
            if editor.project.hasStacks {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack").font(.system(size: 10)).foregroundStyle(Ink.mark)
                    Text("似た写真 \(photos.filter(\.isStacked).count) 枚をしまっています").font(.system(size: 11)).foregroundStyle(Ink.dim).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("全部出す") { editor.edit("似た写真のまとめを解く") { $0.removeStacks() } }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Ink.mark)
                }
            } else {
                Button { editor.groupSimilar() } label: { HStack { Image(systemName: "square.stack"); Text("似た写真をまとめる"); Spacer() } }.buttonStyle(QuietButton(wide: true)).disabled(editor.analyzing > 0)
                    .help("続けて撮った写真や重複を 1 組にし、よく撮れた 1 枚だけを棚に出します。写真そのものは消しません")
            }
        }
    }
}

/// 組の中身を見比べて、使う1枚を選ぶ
struct StackPicker: View {
    let stack: UUID
    let close: () -> Void
    @Environment(Editor.self) private var editor
    var body: some View {
        let list = editor.project.stack(stack)
        VStack(alignment: .leading, spacing: 10) {
            Text("使う 1 枚を選ぶ").font(.system(size: 13, weight: .semibold))
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(190), spacing: 10), count: list.count > 2 ? 3 : 2), spacing: 12) {
                    ForEach(list) { m in
                        VStack(alignment: .leading, spacing: 4) {
                            Button { choose(m.id) } label: {
                                Fitted(item: m).frame(width: 190, height: 142).background(.black).clipShape(RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(m.isStackTop == true ? Ink.mark : .clear, lineWidth: 3))
                                    .overlay(alignment: .topTrailing) { if m.isStackTop == true { Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(Ink.onMark, Ink.mark).padding(7) } }
                            }.buttonStyle(.plain).accessibilityLabel("\(m.name)を使う")
                            HStack {
                                Text(m.name).font(.system(size: 11)).foregroundStyle(Ink.dim).lineLimit(1).truncationMode(.middle); Spacer(minLength: 4)
                                Button("組から外す") { editor.edit("組から外す") { $0.leaveStack(m.id) }; if editor.project.stack(stack).isEmpty { close() } }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Ink.text)
                            }
                        }
                    }
                }
            }.frame(maxHeight: 460)
        }.padding(14).background(Ink.panel).foregroundStyle(Ink.text)
    }
    private func choose(_ id: UUID) {
        var n = 0
        editor.edit("使う 1 枚を選ぶ") { n = $0.setStackTop(id) }
        if n > 0 { editor.toast = "タイムラインで使っている所も入れ替えました" }
    }
    private struct Fitted: View {
        let item: MediaItem
        @State private var image: CGImage?
        var body: some View { ZStack { Color.black; if let image { Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fit) } }.task(id: item.path) { image = await Thumbnails.shared.image(item, pixels: 520) } }
    }
}
