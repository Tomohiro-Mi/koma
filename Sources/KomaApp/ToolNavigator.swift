import SwiftUI
import KomaCore

struct ToolNavigator:View {
    enum Group:String,CaseIterable { case all = "すべて",favorites = "お気に入り",recent = "最近" }
    let selected:EditTool
    let hasProject:Bool
    let focus:Bool
    @Binding var favorites:String
    @Binding var history:String
    let choose:(EditTool)->Void
    @State private var query = ""
    @State private var cursor:EditTool?
    @State private var group = Group.all
    @FocusState private var typing:Bool
    @State private var opened = false

    private var matches:[EditTool] {
        let words = query.split(whereSeparator:\.isWhitespace).map { String($0) }
        let allowed = EditTool.allCases.filter { hasProject || $0 == .queue || $0 == .handoff }
        let pool = group == .all || !words.isEmpty ? allowed :
            Self.codes(group == .favorites ? favorites:history).filter { allowed.contains($0) }
        let filtered = pool.filter { tool in
            let info = tool.info
            let text = [info.title,info.keywords,info.area.rawValue,tool.rawValue].joined(separator:" ")
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
        guard !words.isEmpty else { return filtered }
        // Prefer a visible command name over a match found only in the keywords.
        return filtered.sorted { a,b in
            let count:(EditTool)->Int = { t in words.filter { t.info.title.localizedCaseInsensitiveContains($0) }.count }
            return count(a) > count(b)
        }
    }
    static func codes(_ ids:String) -> [EditTool] {
        ids.split(separator:",").compactMap { EditTool(rawValue:String($0)) }
    }
    static func toggle(_ tool:EditTool,in ids:String) -> String {
        let picked = codes(ids)
        let items = picked.contains(tool) ? picked.filter { $0 != tool }:picked+[tool]
        return items.map(\.rawValue).joined(separator:",")
    }
    static func recent(_ tool:EditTool,in ids:String) -> String {
        ([tool]+codes(ids).filter { $0 != tool }).prefix(16).map(\.rawValue).joined(separator:",")
    }
    private func move(_ delta:Int) {
        let list = matches
        guard !list.isEmpty else { return }
        let i = list.firstIndex(of:cursor ?? selected) ?? (delta > 0 ? -1:0)
        cursor = list[(i+delta+list.count)%list.count]
    }
    private func activate(_ tool:EditTool) {
        choose(tool);typing = false;cursor = tool
    }
    var body:some View {
        let results = matches
        VStack(spacing:10) {
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(Ink.dim)
                TextField("機能を検索",text:$query).textFieldStyle(.plain).focused($typing)
                    .onKeyPress(.upArrow) { move(-1);return .handled }
                    .onKeyPress(.downArrow) { move(1);return .handled }
                    .onSubmit {
                        guard let t = cursor.flatMap({ results.contains($0) ? $0:nil }) ?? results.first else { return }
                        activate(t);query = "";group = .all
                    }
                if !query.isEmpty {
                    Button { query = "";typing = true } label:{ Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                }
            }.padding(.horizontal,8).frame(height:29).background(Ink.canvas,in:RoundedRectangle(cornerRadius:6))
            Picker("絞り込み",selection:$group) {
                ForEach(Group.allCases,id:\.self) { g in Text(g.rawValue).tag(g) }
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small).onChange(of:group) { query = "";typing = false;cursor = nil }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment:.leading,spacing:3) {
                        if query.isEmpty && group == .all {
                            ForEach(EditTool.Area.allCases,id:\.self) { category in
                                let items = results.filter { $0.info.area == category }
                                if !items.isEmpty {
                                    Text(category.rawValue).font(.system(size:11,weight:.semibold)).foregroundStyle(Ink.dim).padding(.top,9).padding(.leading,8)
                                    ForEach(items) { t in row(t) }
                                }
                            }
                        } else {
                            if !query.isEmpty && !results.isEmpty {
                                Text("検索結果 \(results.count) 件　↑ ↓ で選択").font(.caption).foregroundStyle(Ink.dim).padding(.vertical,6)
                            }
                            ForEach(results) { t in row(t) }
                        }
                        if results.isEmpty {
                            ToolHint(!query.isEmpty ? "別の言葉で検索してください。":group == .favorites ? "ツール名の横の星を押すと、ここからすぐ開けます。":"使ったツールがここに並びます。")
                                .padding(.top,12).padding(.horizontal,6)
                        }
                    }
                }.onAppear {
                    reader.scrollTo(selected)
                    if focus && !opened { typing = true;opened = true }
                }
                .onChange(of:query) { cursor = query.isEmpty ? nil:matches.first;reader.scrollTo(cursor ?? selected) }
                .onChange(of:selected) { reader.scrollTo(selected) }
                .onChange(of:cursor) { if let cursor { reader.scrollTo(cursor) } }
            }
        }.padding(.horizontal,10).padding(.top,14).padding(.bottom,8)
            .frame(width:215).background(Ink.panel)
    }
    private func row(_ t:EditTool) -> some View {
        let pinned = Self.codes(favorites).contains(t)
        return Button { activate(t) } label:{
            HStack(spacing:8) {
                Image(systemName:t.info.icon).frame(width:17)
                Text(t.info.title).lineLimit(1).minimumScaleFactor(0.82)
                Spacer(minLength:2)
                if pinned { Image(systemName:"star.fill").font(.caption2).foregroundStyle(Ink.warn) }
            }.padding(.horizontal,8).frame(height:32).contentShape(Rectangle())
                .background(t == selected ? Ink.mark.opacity(0.13):.clear,in:RoundedRectangle(cornerRadius:6))
                .overlay { if typing && t == cursor { RoundedRectangle(cornerRadius:6).stroke(Ink.mark,lineWidth:1.4).padding(1) } }
                .foregroundStyle(t == selected ? Ink.mark:Ink.text)
        }.buttonStyle(.plain).id(t).help(t.info.title+"\n"+t.info.keywords)
            .contextMenu {
                Button(pinned ? "お気に入りから外す":"お気に入りに追加") { favorites = Self.toggle(t,in:favorites) }
                if group == .recent {
                    Button("履歴から外す") { history = Self.codes(history).filter { $0 != t }.map(\.rawValue).joined(separator:",") }
                }
            }
    }
}
