import SwiftUI

@main struct ControlApp: App {
    @State private var link = Link()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            RootView().environment(link).preferredColorScheme(.dark).tint(Ink.mark)
                .onOpenURL { link.offer($0) }
                .onChange(of: phase, initial: true) { _, p in
                    // 裏に回っている間はつながない。戻ったらすぐつなぎ直す。
                    if p == .active { link.resume() } else if p == .background { link.rest() }
                }
        }
    }
}

struct RootView: View {
    @Environment(Link.self) private var link
    @AppStorage("page") private var page = Page.edit
    @State private var showsPairing = false
    /// 幅が足りないときは、時刻を下の操作列に任せる
    @State private var isWide = true

    enum Page: String, CaseIterable {
        case edit, color, sound, buttons
        var label: String { switch self { case .edit: "編集"; case .color: "色"; case .sound: "音"; case .buttons: "ボタン" } }
        var symbol: String { switch self { case .edit: "dial.medium"; case .color: "circle.hexagongrid"; case .sound: "slider.vertical.3"; case .buttons: "square.grid.3x3" } }
    }

    var body: some View {
        @Bindable var link = link
        ZStack {
            if link.paired == nil { PairView() } else { deck }
        }
        .background(Ink.canvas.ignoresSafeArea())
        .alert("この Mac とペアリングしますか？", isPresented: Binding(get: { link.offered != nil }, set: { if !$0 { link.offered = nil } }), presenting: link.offered) { p in
            Button("ペアリングする") { link.pair(p); showsPairing = false }
            Button("やめる", role: .cancel) { link.offered = nil }
        } message: { p in Text("「\(p.name)」の Koma を、この iPad から操作できるようになります。") }
        .sheet(isPresented: $showsPairing) { PairView(isSheet: true).environment(link).preferredColorScheme(.dark).tint(Ink.mark) }
        .animation(.snappy(duration: 0.2), value: link.notice)
    }

    private var deck: some View {
        VStack(spacing: 0) {
            topBar
            ZStack(alignment: .top) {
                Group {
                    switch page {
                    case .edit: EditPage()
                    case .color: ColorPage()
                    case .sound: SoundPage()
                    case .buttons: ButtonsPage()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(!link.isLive).opacity(link.isLive ? 1 : 0.35)
                if let s = link.banner {
                    HStack(spacing: 10) {
                        if link.isWorking, !link.needsPairing { ProgressView().controlSize(.small) }
                        Text(s).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                        if link.needsPairing { Button("読み取り直す") { showsPairing = true }.font(.subheadline.weight(.semibold)).frame(minHeight: 30) }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 11).background(Ink.raised, in: Capsule()).overlay(Capsule().strokeBorder(Ink.line))
                    .padding(.top, 8).transition(.move(edge: .top).combined(with: .opacity)).accessibilityAddTraits(.updatesFrequently)
                }
            }
            TransportBar(showsCode: !isWide).disabled(!link.isLive).opacity(link.isLive ? 1 : 0.35)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > 980 } action: { isWide = $0 }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Menu {
                Section(link.phase == .on ? "接続中" : "接続していません") {
                    ForEach(link.pairings) { p in
                        Button { link.use(p) } label: { if p.id == link.paired?.id { Label(p.name, systemImage: "checkmark") } else { Text(p.name) } }
                    }
                }
                Button("Mac を追加・読み取り直す…", systemImage: "plus") { showsPairing = true }
                if let p = link.paired { Button("「\(p.name)」を外す", systemImage: "trash", role: .destructive) { link.forget(p) } }
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(link.phase == .on ? Ink.good : Ink.warn).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(link.status.isOpen ? link.status.name : "Koma").font(.subheadline.weight(.semibold)).foregroundStyle(Ink.text).lineLimit(1)
                        Text(link.paired?.name ?? "").font(.caption2).foregroundStyle(Ink.dim).lineLimit(1)
                    }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityLabel("接続先 \(link.paired?.name ?? "") \(link.phase == .on ? "接続中" : "切断")")
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Tap("arrow.uturn.backward", link.status.undo.map { "\($0)を取り消す" } ?? "取り消す", isEnabled: link.status.undo != nil && link.isLive) { link.send(.undo) }
                Tap("arrow.uturn.forward", link.status.redo.map { "\($0)をやり直す" } ?? "やり直す", isEnabled: link.status.redo != nil && link.isLive) { link.send(.redo) }
            }
            Picker("画面", selection: $page) { ForEach(Page.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.segmented).frame(maxWidth: 320)
        }
        .padding(.horizontal, 16).frame(height: 58).background(Ink.panel)
        .overlay { Text(link.transport.code).font(.system(size: 25, weight: .medium, design: .monospaced)).foregroundStyle(link.transport.isPlaying ? Ink.mark : Ink.text).allowsHitTesting(false).offset(x: -60).opacity(isWide ? 1 : 0) }
    }
}
