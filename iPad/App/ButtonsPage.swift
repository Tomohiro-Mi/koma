import SwiftUI

/// よく使う操作を好きな順に並べる
struct ButtonsPage: View {
    @Environment(Link.self) private var link
    @AppStorage("buttons") private var saved = "split,head,tail,rippleDelete,markMain,enabled,in,out,extract,marker,nextMark,freeze,nudgeL,nudgeR,rollBack,rollNext,slipL,slipR,snap,loop,around,range,mixer,monitor"
    @State private var isEditing = false
    @State private var showsPicker = false
    private var ids: [String] { saved.split(separator: ",").map(String.init) }
    private func write(_ v: [String]) { saved = v.joined(separator: ",") }
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(isEditing ? "ドラッグで並べ替え、× で外します" : "ボタンを押すと Mac で実行します").font(.subheadline).foregroundStyle(Ink.dim)
                Spacer()
                if isEditing { Button("追加", systemImage: "plus") { showsPicker = true }.frame(minHeight: 44).padding(.horizontal, 10) }
                Button(isEditing ? "完了" : "編集") { isEditing.toggle() }.fontWeight(.semibold).frame(minWidth: 60, minHeight: 44)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 10)], spacing: 10) {
                    ForEach(ids, id: \.self) { id in
                        CommandKey(id: id).frame(height: 88).allowsHitTesting(!isEditing)
                            .overlay(alignment: .topTrailing) {
                                if isEditing { Button { write(ids.filter { $0 != id }) } label: { Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(Ink.onMark, Ink.mark).frame(width: 44, height: 44) }.offset(x: 10, y: -10).accessibilityLabel("外す") }
                            }
                            .modifier(Rearrange(id: id, isOn: isEditing) { moved in
                                var v = ids; guard moved != id, let a = v.firstIndex(of: moved), let b = v.firstIndex(of: id) else { return }
                                v.remove(at: a); v.insert(moved, at: b); withAnimation(.snappy) { write(v) }
                            })
                    }
                }.padding(.top, 8)
            }
        }.padding(14)
        .sheet(isPresented: $showsPicker) { CommandPicker(chosen: Set(ids)) { id in write(ids.contains(id) ? ids.filter { $0 != id } : ids + [id]) }.preferredColorScheme(.dark).tint(Ink.mark) }
    }
}
private struct Rearrange: ViewModifier {
    let id: String, isOn: Bool
    let drop: (String) -> Void
    func body(content: Content) -> some View {
        if isOn { content.contentShape(Rectangle()).draggable(id).dropDestination(for: String.self) { s, _ in s.first.map(drop); return true } } else { content }
    }
}
private struct CommandPicker: View {
    let chosen: Set<String>
    let toggle: (String) -> Void
    @Environment(Link.self) private var link
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var body: some View {
        let list = link.commands.filter { query.isEmpty || $0.label.localizedStandardContains(query) }
        let sections = list.reduce(into: [String]()) { if !$0.contains($1.section) { $0.append($1.section) } }
        NavigationStack {
            List {
                ForEach(sections, id: \.self) { s in
                    Section(s) {
                        ForEach(list.filter { $0.section == s }) { c in
                            Button { toggle(c.id) } label: { HStack { Label(c.label, systemImage: commandSymbol(c.id)).foregroundStyle(Ink.text); Spacer(); if chosen.contains(c.id) { Image(systemName: "checkmark").foregroundStyle(Ink.mark) } } }.accessibilityAddTraits(chosen.contains(c.id) ? .isSelected : [])
                        }
                    }
                }
            }.searchable(text: $query, prompt: "操作を検索").navigationTitle("ボタンを選ぶ").navigationBarTitleDisplayMode(.inline).toolbar { Button("完了") { dismiss() } }
        }
    }
}
