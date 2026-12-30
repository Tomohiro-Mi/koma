import AVFoundation
import SwiftUI
import VisionKit

struct PairView: View {
    var isSheet = false
    @Environment(Link.self) private var link
    @Environment(\.dismiss) private var dismiss
    @State private var showsScanner = false
    @State private var target: Link.Nearby?
    @State private var problem = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Koma Control").font(.largeTitle.bold())
                    Text("Mac の Koma を、手元のホイールとボタンで動かします。").foregroundStyle(Ink.dim)
                }
                VStack(alignment: .leading, spacing: 13) {
                    step(1, "Mac の Koma で作品を開き、⌘K を押して「iPad コントローラ」を選びます。")
                    step(2, "「iPad の接続を受け付ける」を入れます。")
                    step(3, "表示された QR を、この iPad で読み取ります。")
                }
                Button { scan() } label: { Label("QR を読み取る", systemImage: "qrcode.viewfinder").font(.headline) }.buttonStyle(KeyStyle(isStrong: true)).frame(width: 260, height: 54)
                if !problem.isEmpty { Text(problem).foregroundStyle(Ink.warn) }
                VStack(alignment: .leading, spacing: 10) {
                    Text("文字を入力してつなぐ").font(.headline)
                    if let s = link.searchProblem { Text(s).foregroundStyle(Ink.warn) }
                    else if link.nearby.isEmpty { HStack(spacing: 10) { ProgressView(); Text("近くの Mac を探しています").foregroundStyle(Ink.dim) }.frame(minHeight: 44) }
                    ForEach(link.nearby) { m in
                        Button { target = m } label: {
                            HStack { Image(systemName: "desktopcomputer"); Text(m.name); Spacer(); Image(systemName: "chevron.right").foregroundStyle(Ink.faint) }.padding(.horizontal, 16)
                        }.buttonStyle(KeyStyle()).frame(height: 52)
                    }
                }
            }.padding(36).frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
        }
        .foregroundStyle(Ink.text).background(Ink.canvas.ignoresSafeArea())
        .overlay(alignment: .topTrailing) { if isSheet { Button("閉じる") { dismiss() }.padding(20) } }
        .fullScreenCover(isPresented: $showsScanner) { ScannerView { url in showsScanner = false; found(url) } }
        .sheet(item: $target) { m in CodeView(mac: m) { link.pair($0); if isSheet { dismiss() } }.presentationDetents([.medium]).preferredColorScheme(.dark).tint(Ink.mark) }
    }
    private func step(_ n: Int, _ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) { Text("\(n)").font(.headline.monospacedDigit()).foregroundStyle(Ink.mark); Text(s) }
    }
    private func scan() {
        problem = ""
        Task {
            guard DataScannerViewController.isSupported else { problem = "この端末では QR を読み取れません。下の文字入力を使ってください。"; return }
            guard await AVCaptureDevice.requestAccess(for: .video) else { problem = "設定でカメラを許可するか、下の文字入力を使ってください。"; return }
            showsScanner = true
        }
    }
    private func found(_ s: String) {
        // 自分で読み取ったものは、もう一度たずねない
        if let u = URL(string: s), let p = RemotePairing(url: u) { link.pair(p); if isSheet { dismiss() } } else { problem = "Koma のペアリング用の QR ではありませんでした。" }
    }
}

private struct CodeView: View {
    let mac: Link.Nearby
    let done: (RemotePairing) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool
    private var secret: Data? { RemotePairing.secret(code: text) }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(mac.name).font(.title2.bold())
            Text("Mac の QR の横にある 16 文字を入力してください。").foregroundStyle(Ink.dim)
            TextField("XXXX-XXXX-XXXX-XXXX", text: $text).font(.system(size: 24, weight: .medium, design: .monospaced)).textInputAutocapitalization(.characters).autocorrectionDisabled().keyboardType(.asciiCapable)
                .focused($focused).padding(14).background(Ink.raised, in: RoundedRectangle(cornerRadius: 10)).onSubmit(join).accessibilityLabel("ペアリングの文字")
            HStack {
                Button("やめる") { dismiss() }.buttonStyle(KeyStyle()).frame(width: 120, height: 48)
                Button("つなぐ", action: join).font(.headline).buttonStyle(KeyStyle(isStrong: true)).frame(width: 160, height: 48).disabled(secret == nil)
            }
            Spacer()
        }.padding(28).foregroundStyle(Ink.text).frame(maxWidth: .infinity, alignment: .leading).background(Ink.panel.ignoresSafeArea()).onAppear { focused = true }
    }
    private func join() { if let s = secret { dismiss(); done(RemotePairing(id: mac.id, name: mac.name, secret: s)) } }
}

private struct ScannerView: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Scanner(found: found).ignoresSafeArea()
            .overlay(alignment: .top) { Text("Mac に出ている QR に向けてください").font(.headline).padding(.horizontal, 20).padding(.vertical, 12).background(.black.opacity(0.7), in: Capsule()).foregroundStyle(.white).padding(.top, 24) }
            .overlay(alignment: .bottom) { Button("やめる") { dismiss() }.font(.headline).buttonStyle(KeyStyle()).frame(width: 160, height: 52).padding(.bottom, 32) }
    }
}
private struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let v = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        v.delegate = context.coordinator; return v
    }
    func updateUIViewController(_ v: DataScannerViewController, context: Context) { if !v.isScanning { try? v.startScanning() } }
    static func dismantleUIViewController(_ v: DataScannerViewController, coordinator: Coordinator) { v.stopScanning() }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var isDone = false
        init(_ f: @escaping (String) -> Void) { found = f }
        func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for i in items { if !isDone, case .barcode(let b) = i, let t = b.payloadStringValue { isDone = true; found(t) } }
        }
    }
}
