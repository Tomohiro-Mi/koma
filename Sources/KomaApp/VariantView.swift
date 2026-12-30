import AppKit
import KomaCore
import KomaRender
import SwiftUI
import UniformTypeIdentifiers

/// 列を選び、表のセルを直しながら実際のフレームで確認する。シートを閉じても元の作品は変わらない。
struct VariantView: View {
    private struct Cell: Hashable { let row: UUID; let column: String }
    private struct Preview: Equatable {
        let frame: Int
        let row: VariantTable.Row
        let columns: Set<String>
        let original: Bool
    }
    @Environment(\.dismiss) private var dismiss
    @State private var table: VariantTable
    @State private var previous: VariantTable?
    @State private var selected: UUID
    @State private var at: Double
    @State private var search = ""
    @State private var showOriginal = false
    @State private var image: CGImage?
    @State private var previewFailure: String?
    @State private var useVideo = false
    @State private var size = 1080
    @State private var error: String?
    @State private var notice: String?
    @State private var result: URL?
    @State private var progress = 0.0
    @State private var phase = ""
    @State private var work: Task<Void, Never>?
    @FocusState private var cell: Cell?

    init(_ table: VariantTable, at frame: Int) {
        _table = State(initialValue: table)
        _selected = State(initialValue: table.rows[0].id)
        let target = table.columns.first(where: { $0.start <= frame && $0.preview >= frame })?.preview
        _at = State(initialValue: Double(target ?? table.columns.first?.preview ?? frame))
    }

    private var p: Project { table.original }
    private var current: VariantTable.Row { table.rows.first { $0.id == selected } ?? table.rows[0] }
    private var preview: Preview { Preview(frame: Int(at), row: current, columns: table.selected, original: showOriginal) }
    private var active: Bool { work == nil && result == nil }
    private var help: String {
        if let cell, let field = table.fields.first(where: { $0.id == cell.column }) { return field.help }
        return "1 行につき 1 版。空欄には元の値を使います。作成した .koma は元の素材を参照します。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("表から差し替え版を作る", systemImage: "tablecells").font(.system(size: 18, weight: .bold))
                Spacer()
                Text(p.name).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.dim)
            }
            if table.fields.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "character.textbox").font(.system(size: 28)).foregroundStyle(Ink.mark)
                    Text("先に、差し替えられるクリップを追加してください。").fontWeight(.semibold)
                    Text("題字、字幕、名前と肩書き、グラフ、3D の物体を選べます。\n非表示のトラックや無効なクリップは一覧に出ません。")
                        .multilineTextAlignment(.center).foregroundStyle(Ink.dim)
                    Button("編集に戻る") { dismiss() }.buttonStyle(MarkButton()).keyboardShortcut(.cancelAction)
                }.frame(maxWidth: .infinity).padding(.vertical, 26)
            } else {
                HStack(spacing: 16) {
                    fieldList.frame(width: 327)
                    viewer
                }.frame(height: 272)
                .disabled(!active)
                HStack(spacing: 7) {
                    Text("版の一覧").font(.system(size: 13, weight: .semibold))
                    Text("\(table.rows.count) 行").foregroundStyle(Ink.dim)
                    IconButton(symbol: "plus", name: "空の行を追加", isEnabled: table.rows.count < VariantTable.maxRows) { append(false) }
                    IconButton(symbol: "plus.square.on.square", name: "選んだ行を複製", isEnabled: table.rows.count < VariantTable.maxRows) { append(true) }
                    IconButton(symbol: "minus", name: "選んだ行を削除", isEnabled: table.rows.count > 1) { remove() }
                    Spacer()
                    if previous != nil {
                        Button("前の表に戻す") { if let previous { replace(previous) } }.buttonStyle(QuietButton())
                    }
                    Button("例を入れる") { sample() }.buttonStyle(QuietButton()).disabled(table.selected.isEmpty)
                    Button("列名をコピー") { copyHeader() }.buttonStyle(QuietButton()).disabled(table.selected.isEmpty)
                    Button("表を貼り付け") { paste() }.buttonStyle(QuietButton())
                    Button("CSV を開く…") { read() }.buttonStyle(QuietButton()).help("UTF-8 の CSV・TSV で表を置き換えます。")
                }.disabled(!active)
                grid.frame(height: 147).disabled(!active)
                footer.frame(height: 62)
            }
        }.font(.system(size: 12)).padding(20).frame(width: table.fields.isEmpty ? 530 : 946)
            .background(Ink.panel).foregroundStyle(Ink.text)
            .onChange(of: cell) { _, next in
                guard let next else { return }
                selected = next.row; showOriginal = false
                if let field = table.fields.first(where: { $0.id == next.column }) { at = Double(field.preview) }
            }
            .interactiveDismissDisabled(work != nil)
    }

    private var candidates: [VariantTable.Field] {
        if search.isEmpty { return table.fields }
        return table.fields.filter { "\($0.id) \($0.original) \($0.name)".localizedCaseInsensitiveContains(search) }
    }
    private var fieldList: some View {
        VStack(spacing: 7) {
            HStack {
                Text("差し替える項目").fontWeight(.semibold)
                Spacer()
                Text("\(table.selected.count) / \(VariantTable.maxColumns)").monospacedDigit().foregroundStyle(Ink.dim)
                Button("選択を解除") { table.selected = []; notice = nil; error = nil }
                    .buttonStyle(QuietButton()).disabled(table.selected.isEmpty)
            }
            SearchField(text: $search, prompt: "項目や元の文字を検索")
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(candidates) { f in
                        let chosen = table.selected.contains(f.id)
                        HStack(spacing: 5) {
                            Toggle(f.id, isOn: Binding(get: { chosen }, set: { state in
                                if state { table.selected.insert(f.id) } else { table.selected.remove(f.id) }
                                inspect(f)
                            })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel(f.id)
                                .disabled(!chosen && table.selected.count >= VariantTable.maxColumns)
                            Button { inspect(f) } label: {
                                HStack(spacing: 7) {
                                    Text(f.id).frame(width: 57, alignment: .leading).foregroundStyle(chosen ? Ink.mark : Ink.dim)
                                    if case .model = f.target {
                                        Circle().fill(Color(RGBA(hex: f.original))).frame(width: 11)
                                    }
                                    Text(f.original.isEmpty ? f.name : f.original).lineLimit(1)
                                    Spacer(minLength: 1)
                                    Text(Timecode.string(frame: f.start, fps: p.fps)).monospacedDigit().font(.system(size: 10)).foregroundStyle(Ink.dim)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help("\(f.name)　\(f.original.prefix(120))\n\(f.help)")
                        }.padding(.horizontal, 6).frame(height: 29)
                            .background(chosen ? Ink.raised : .clear, in: RoundedRectangle(cornerRadius: 4))
                    }
                    if candidates.isEmpty { Text("一致する項目がありません。").foregroundStyle(Ink.dim).padding() }
                }.padding(5)
            }.background(Ink.canvas, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var viewer: some View {
        let key = preview
        return VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                Color.black
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let message = previewFailure {
                    Text(message).multilineTextAlignment(.center).foregroundStyle(Ink.warn).padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text(showOriginal ? "元の作品" : current.name).fontWeight(.semibold).lineLimit(1).padding(.horizontal, 9)
                    .padding(.vertical, 4).background(.black.opacity(0.66), in: Capsule()).padding(8)
            }.clipShape(RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 10) {
                Button(showOriginal ? "差し替え後を表示" : "元の作品と比較") { showOriginal.toggle() }
                    .buttonStyle(QuietButton(isOn: showOriginal))
                Slider(value: $at, in: 0...Double(max(1,p.duration-1)), step: 1).controlSize(.small)
                    .accessibilityLabel("見本の位置").disabled(p.duration <= 1)
                Text(Timecode.string(frame: Int(at), fps: p.fps)).monospacedDigit().foregroundStyle(Ink.dim)
            }
        }.task(id: key) {
            guard active else { return }
            do {
                try await Task.sleep(for: .milliseconds(150))
                let source = key.original || key.columns.isEmpty ? p : try table.project(for: key.row)
                let k = min(960/Double(source.settings.width), 540/Double(source.settings.height))
                let size = CGSize(width: max(2,(Double(source.settings.width)*k/2).rounded()*2),
                                  height: max(2,(Double(source.settings.height)*k/2).rounded()*2))
                let frame = min(key.frame,max(0,source.duration-1))
                let still = try await Exporter.still(source, frame: frame, size: size)
                try Task.checkCancellation()
                image = still; previewFailure = nil
            } catch {
                if !Task.isCancelled { image = nil; previewFailure = error.localizedDescription }
            }
        }
    }

    private func inspect(_ field: VariantTable.Field) {
        cell = nil; showOriginal = false; at = Double(field.preview)
        notice = field.help; error = nil
    }

    private var grid: some View {
        let fields = table.columns
        let width = max(156, (842 / Double(1 + fields.count)).rounded(.down))
        return ScrollViewReader { scroll in
            ScrollView([.horizontal,.vertical]) {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: .sectionHeaders) {
                    Section {
                        ForEach(Array(table.rows.enumerated()), id: \.element.id) { index, row in
                            HStack(spacing: 3) {
                                Button { selected = row.id; cell = nil; showOriginal = false } label: {
                                    Text("\(index+1)").monospacedDigit().fontWeight(.semibold)
                                        .foregroundStyle(selected == row.id ? Ink.onMark : Ink.dim)
                                        .frame(width: 36, height: 27)
                                        .background(selected == row.id ? Ink.mark : Ink.panel, in: RoundedRectangle(cornerRadius: 4))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).help("この版を確認")
                                input(index, row, nil, width)
                                ForEach(fields) { field in input(index, row, field, width) }
                            }.id(row.id)
                        }
                    } header: {
                        HStack(spacing: 3) {
                            Text("").frame(width: 36)
                            Text("版名").padding(.leading, 8).frame(width: width, alignment: .leading)
                            ForEach(fields) { field in
                                Button { inspect(field) } label: {
                                    HStack {
                                        Text(field.id)
                                        Text(field.original).foregroundStyle(Ink.dim).lineLimit(1)
                                        Spacer(minLength: 1)
                                    }.padding(.horizontal, 8).frame(width: width).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(field.help)
                            }
                        }.fontWeight(.medium).frame(height: 26).background(Ink.panel)
                    }
                }.padding(.horizontal, 4).padding(.bottom, 9)
            }.background(Ink.canvas, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Ink.line) }
                .onChange(of: table.rows.count) { _,_ in scroll.scrollTo(selected) }
        }
    }

    private func input(_ i: Int, _ row: VariantTable.Row, _ field: VariantTable.Field?, _ width: Double) -> some View {
        let id = Cell(row: row.id, column: field?.id ?? "版名")
        let value = Binding<String>(get: {
            guard table.rows.indices.contains(i), table.rows[i].id == row.id else { return "" }
            if let field { return table.rows[i].values[field.id] ?? "" }
            return table.rows[i].name
        }, set: { text in
            guard table.rows.indices.contains(i), table.rows[i].id == row.id else { return }
            if let field { table.rows[i].values[field.id] = text }
            else { table.rows[i].name = text }
            error = nil; notice = nil
        })
        return TextField(field?.original ?? "版名", text: value).textFieldStyle(.plain)
            .focused($cell, equals: id).padding(.horizontal, 8)
            .frame(width: width, height: 27).background(row.id == selected ? Ink.raised : Ink.panel, in: RoundedRectangle(cornerRadius: 4))
            .overlay { if cell == id { RoundedRectangle(cornerRadius: 4).strokeBorder(Ink.mark) } }
            .accessibilityLabel("\(i+1) 行目 \(id.column)")
            .help(field?.help ?? "保存する作品名を入力します。")
    }

    @ViewBuilder private var footer: some View {
        if let result {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(table.rows.count) 版を作りました。元の作品はそのままです。").fontWeight(.semibold)
                    Text(result.path).textSelection(.enabled).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.dim)
                }
                Spacer()
                Button("Finder で表示") { NSWorkspace.shared.open(result) }.buttonStyle(QuietButton())
                Button("閉じる") { dismiss() }.buttonStyle(MarkButton()).keyboardShortcut(.defaultAction)
            }
        } else if work != nil {
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(phase).lineLimit(1)
                    ProgressView(value: progress).tint(Ink.mark)
                }
                Button("中止") { work?.cancel() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(error ?? notice ?? help).lineLimit(1).foregroundStyle(error == nil ? Ink.dim : Ink.warn)
                    .help(error ?? notice ?? help)
                HStack(spacing: 12) {
                    Label("編集できる .koma", systemImage: "doc").foregroundStyle(Ink.dim)
                    Toggle("MP4 も作る", isOn: $useVideo).toggleStyle(.checkbox)
                    if useVideo {
                        Picker("短辺", selection: $size) {
                            Text("720p").tag(720); Text("1080p").tag(1080); Text("2160p").tag(2160)
                        }.controlSize(.small).fixedSize()
                    }
                    Spacer()
                    Button("やめる") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                    Button("\(table.rows.count) 版を作る…") { create() }.buttonStyle(MarkButton())
                        .disabled(table.selected.isEmpty)
                }
            }
        }
    }

    private func append(_ duplicate: Bool) {
        guard table.rows.count < VariantTable.maxRows else { return }
        let row = VariantTable.Row("版 " + String(format: "%02d", table.rows.count+1), duplicate ? current.values : [:])
        table.rows.append(row)
        cell = nil; selected = row.id; showOriginal = false; notice = nil; error = nil
    }
    private func remove() {
        guard table.rows.count > 1, let i = table.rows.firstIndex(where: { $0.id == selected }) else { return }
        cell = nil; previous = table
        table.rows.remove(at: i)
        selected = table.rows[min(i,table.rows.count-1)].id
        error = nil; notice = nil
    }
    private func replace(_ next: VariantTable) {
        cell = nil; previous = table
        table = next
        selected = next.rows[0].id
        if let f = next.columns.first { at = Double(f.preview) }
        showOriginal = false; error = nil; notice = nil
    }
    private func sample() {
        var next = table
        let names = ["朝焼け","夕暮れ","潮の満ち引き"]
        let words = ["Dawn","Dusk","Tide"]
        let colors = ["#FF8765","#CA8BFF","#4AE1D9"]
        let numbers = ["12 18 30 46 58 66 80 98","98 80 66 58 46 30 18 12","18 40 94 65 30 45 78 96"]
        next.rows = names.indices.map { i in
            var row = VariantTable.Row(names[i])
            for field in table.columns {
                switch field.target {
                case .series: row.values[field.id] = numbers[i]
                case .model: row.values[field.id] = colors[i]
                case .secondary: row.values[field.id] = names[i]
                case .primary where field.original == "%": continue
                default: row.values[field.id] = words[i]
                }
            }
            return row
        }
        replace(next)
    }

    private func copyHeader() {
        let board = NSPasteboard.general
        board.clearContents()
        if board.setString(table.header.joined(separator: "\t"), forType: .string) {
            notice = "列名をコピーしました。表計算ソフトの 1 行目に貼り、2 行目から内容を入力します。"
            error = nil
        } else { error = "列名をコピーできませんでした。" }
    }
    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            error = "貼り付ける表がありません。表計算ソフトでセルをコピーしてください。"; return
        }
        do { replace(try table.importing(text)) } catch { self.error = error.localizedDescription }
    }
    private func read() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        guard let url = panel.ask() else { return }
        do { replace(try table.importing(file: url)) } catch { self.error = error.localizedDescription }
    }
    private func create() {
        cell = nil
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.prompt = "ここに作る"
        guard let folder = panel.ask() else { return }
        let batch = VariantBatch(table, movieSize: useVideo ? size : nil)
        error = nil; progress = 0; phase = "表を確認しています"
        work = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "差し替え版を作る")
            defer { ProcessInfo.processInfo.endActivity(activity); work = nil }
            do {
                let url = try await batch.write(into: folder) { value, label in
                    Task { @MainActor in
                        guard work != nil, value >= progress else { return }
                        progress = value; phase = label
                    }
                }
                result = url
            } catch { self.error = Task.isCancelled ? "作成を中止しました。" : error.localizedDescription }
        }
    }
}
