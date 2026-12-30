import AppKit
import KomaCore
import SwiftUI

/// 操作手順を隣に置いたまま編集できるよう、書き出しなどのシートとは別の窓にする。
@MainActor final class GuideWindow {
    static let shared = GuideWindow()
    private(set) var panel: NSPanel?
    func show() {
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        let panel = NSPanel(contentRect: CGRect(x: 0,y: 0,width: 870,height: 660),
                            styleMask: [.titled,.closable,.resizable,.miniaturizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "Koma ユーザーガイド"
        panel.contentMinSize = CGSize(width: 620,height: 440)
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = NSHostingView(rootView: GuideView().preferredColorScheme(.dark).tint(Ink.mark))
        panel.center()
        panel.setFrameAutosaveName("KomaGuide")
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }
}

private struct GuideBook {
    struct Line: Identifiable {
        let id: Int
        let source: String
        var caption: String? {
            guard source.hasPrefix("!["), let close = source.range(of: "](") else { return nil }
            return String(source[source.index(source.startIndex, offsetBy: 2)..<close.lowerBound])
        }
        var text: String { caption ?? source }
    }
    struct Chapter: Identifiable {
        let id: Int, title: String
        var lines: [Line] = []
        var index: String { String(format: "%02d", id+1) }
        func hit(_ words: [String]) -> Bool {
            words.allSatisfy { word in title.localizedStandardContains(word) || lines.contains { $0.text.localizedStandardContains(word) } }
        }
    }
    struct Picture: Identifiable { let url: URL, caption: String; var id: URL { url } }
    let root: URL, pdf: URL?
    private(set) var chapters = [Chapter]()

    init() {
        var source = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("Guide")
        var printFile = source.appendingPathComponent("Koma-User-Guide-ja.pdf")
        #if DEBUG
        if !FileManager.default.fileExists(atPath: source.appendingPathComponent("USER_GUIDE.md").path) {
            let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            source = repo.appendingPathComponent("docs")
            printFile = repo.appendingPathComponent("output/pdf/Koma-User-Guide-ja.pdf")
        }
        #endif
        root = source
        pdf = FileManager.default.fileExists(atPath: printFile.path) ? printFile : nil
        guard let text = try? String(contentsOf: source.appendingPathComponent("USER_GUIDE.md"), encoding: .utf8) else { return }
        for (i,line) in text.components(separatedBy: .newlines).enumerated() {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("## ") { chapters.append(Chapter(id: chapters.count, title: String(s.dropFirst(3)))) }
            else if !s.isEmpty, !chapters.isEmpty { chapters[chapters.count-1].lines.append(Line(id: i, source: s)) }
        }
    }
    func picture(_ line: Line) -> Picture? {
        guard let caption = line.caption, let start = line.source.range(of: "](guide/"), line.source.last == ")" else { return nil }
        let file = String(line.source[start.upperBound...].dropLast())
        guard !file.contains("/"), file.hasSuffix(".png") else { return nil }
        return Picture(url: root.appendingPathComponent("guide").appendingPathComponent(file), caption: caption)
    }
}

private struct GuideView: View {
    private let book = GuideBook()
    @State private var query = ""
    @State private var page = 0
    @State private var image: GuideBook.Picture?
    @FocusState private var search: Bool
    private var words: [String] { query.split(whereSeparator: \.isWhitespace).map(String.init) }
    private var results: [GuideBook.Chapter] {
        let terms = words
        guard !terms.isEmpty else { return book.chapters }
        let matching = book.chapters.filter { $0.hit(terms) }
        func titleMatches(_ item: GuideBook.Chapter) -> Bool {
            terms.allSatisfy { item.title.localizedStandardContains($0) }
        }
        return matching.filter(titleMatches) + matching.filter { !titleMatches($0) }
    }
    private var current: GuideBook.Chapter? { results.first(where: { $0.id == page }) ?? results.first }
    private func hit(_ line: GuideBook.Line) -> Bool { words.contains { line.text.localizedStandardContains($0) } }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    KomaMark().frame(width: 26,height: 20)
                    Text("Koma ガイド").font(.system(size: 17, weight: .semibold))
                }.padding(.top, 6)
                SearchField(text: $query, prompt: "操作やキーを検索").focused($search)
                if !words.isEmpty { Text("\(results.count) 章が一致").font(.system(size: 11)).foregroundStyle(Ink.dim) }
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 3) {
                            ForEach(results) { chapter in
                                let on = chapter.id == current?.id
                                Button { page = chapter.id; search = false } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(chapter.index).font(.system(size: 11).monospacedDigit()).foregroundStyle(on ? Ink.mark : Ink.faint)
                                        Text(chapter.title).font(.system(size: 12.5, weight: on ? .semibold : .regular))
                                            .foregroundStyle(on ? Ink.text : Ink.dim).multilineTextAlignment(.leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                    }.padding(.horizontal, 7).padding(.vertical, 8)
                                        .background(on ? Ink.raised : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                                }.buttonStyle(.plain).id(chapter.id).accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                    }.onChange(of: current?.id) { if let i = current?.id { scroll.scrollTo(i) } }
                }
                if let u = book.pdf {
                    Button { NSWorkspace.shared.open(u) } label: { Label("印刷用 PDF を開く", systemImage: "doc.richtext") }
                        .buttonStyle(QuietButton(wide: true))
                }
            }.onChange(of: query) { if let first = results.first, !words.isEmpty { page = first.id } }
            .padding(14).frame(width: 225).background(Ink.panel)
            if let chapter = current {
                VStack(spacing: 0) {
                    HStack {
                        Text(chapter.index).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(Ink.mark)
                        Text(chapter.title).font(.system(size: 18, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        IconButton(symbol: "chevron.left", name: "前の章", isEnabled: chapter.id != results.first?.id) { step(-1) }
                        IconButton(symbol: "chevron.right", name: "次の章", isEnabled: chapter.id != results.last?.id) { step(1) }
                    }.padding(.horizontal, 20).padding(.vertical, 14)
                    Divider()
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Color.clear.frame(height: 1).id(-1)
                                ForEach(chapter.lines) { line in
                                    content(line)
                                        .padding(.vertical, hit(line) ? 4 : 0)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(hit(line) ? Ink.mark.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 4))
                                        .id(line.id)
                                }
                                if let i = results.firstIndex(where: { $0.id == chapter.id }), i+1 < results.count {
                                    Button("次へ　\(results[i+1].title)　→") { step(1) }.buttonStyle(QuietButton()).padding(.top, 10)
                                }
                            }.padding(.horizontal,22).padding(.bottom,22).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                        }.task(id: "\(chapter.id) \(query)") {
                            let target = chapter.title.localizedStandardContains(query) || words.isEmpty ? -1 : chapter.lines.first(where: hit)?.id ?? -1
                            await Task.yield()
                            if !Task.isCancelled { scroll.scrollTo(target, anchor: .top) }
                        }
                    }
                }
            } else {
                ContentUnavailableView("該当する章がありません", systemImage: "magnifyingglass", description: Text("別の語で探すか、検索欄を空にしてください。"))
            }
        }.foregroundStyle(Ink.text).background(Ink.canvas).onAppear { search = true }
            .sheet(item: $image) { picture in GuideZoom(picture: picture) }
    }

    @ViewBuilder private func content(_ line: GuideBook.Line) -> some View {
        let s = line.source
        if let figure = book.picture(line) {
            Button { image = figure } label: {
                VStack(alignment: .leading, spacing: 7) {
                    if let img = NSImage(contentsOf: figure.url) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    Label(figure.caption, systemImage: "plus.magnifyingglass").font(.system(size: 12)).foregroundStyle(Ink.dim)
                }.padding(9).background(Ink.panel, in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).accessibilityLabel(figure.caption + "を拡大")
        } else if s.hasPrefix("### ") {
            Text(String(s.dropFirst(4))).font(.system(size: 15.5, weight: .semibold)).padding(.top, 6).textSelection(.enabled)
        } else if s.hasPrefix("> ") {
            paragraph(String(s.dropFirst(2))).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Ink.panel, in: RoundedRectangle(cornerRadius: 5))
                .overlay(alignment: .leading) { Rectangle().fill(Ink.mark).frame(width: 2) }
        } else if let split = s.range(of: ". "), let n = Int(s[..<split.lowerBound]) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(n)").font(.system(size: 13,weight: .bold).monospacedDigit()).foregroundStyle(Ink.mark)
                paragraph(String(s[split.upperBound...]))
            }
        } else if s.hasPrefix("- ") { paragraph("•  " + String(s.dropFirst(2))) }
        else { paragraph(s) }
    }
    private func paragraph(_ s: String) -> some View {
        let content = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(content ?? AttributedString(s)).font(.system(size: 13.5)).lineSpacing(5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
    private func step(_ delta: Int) {
        if let index = results.firstIndex(where: { $0.id == current?.id }), results.indices.contains(index+delta) { page = results[index+delta].id }
    }
}

private struct GuideZoom: View {
    let picture: GuideBook.Picture
    @State private var zoom = 1.0
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(picture.caption).lineLimit(2); Spacer()
                Image(systemName: "magnifyingglass")
                Slider(value: $zoom, in: 1...3).frame(width: 120)
                Button("閉じる") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
            }
            if let img = NSImage(contentsOf: picture.url) {
                ScrollView([.horizontal,.vertical]) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(width: 770*zoom)
                }
            }
        }.padding(16).frame(width: 812,height: 560).background(Ink.canvas).foregroundStyle(Ink.text)
    }
}
