import SwiftUI
import KomaCore
import KomaRender

struct CredentialTool: View {
    @State private var file: URL?
    @State private var certificate: URL?
    @State private var key: URL?
    @State private var title = ""
    @State private var method = ContentCredential.Algorithm.es256
    @State private var result: CredentialReport?
    @State private var job = ToolTask()
    @State private var confirm = false
    @State private var destination: URL?
    @State private var showSigning = false
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            ToolHint("ファイルに埋め込まれた C2PA 情報を、この Mac で確認します。オンラインの証明書失効確認や外部マニフェストの取得は行いません。")
            if !ContentCredential.available { ToolHint("署名ツールを利用できません。Koma の配布版に含まれる c2patool が必要です。",warning:true) }
            else {
                HStack {
                    Button("ファイルを選ぶ…") {
                        if let url = ToolFile.choose(ContentCredential.extensions) {
                            file = url; result = nil; title = url.deletingPathExtension().lastPathComponent
                            job.status = ""; job.failure = ""
                        }
                    }.buttonStyle(QuietButton())
                    Text(file?.lastPathComponent ?? "未選択").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("検証") { if let file { verify(file) } }.buttonStyle(MarkButton()).disabled(file == nil)
                }.disabled(job.working)
                ToolStatus(job)
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        if let report = result { details(report) }
                        if let file {
                            DisclosureGroup("編集済みファイルに署名を追加",isExpanded:$showSigning) {
                                signing(file).padding(.top,6)
                            }.disabled(job.working)
                        }
                    }.padding(.trailing,6)
                }
            }
        }.alert("選んだ証明書で編集済みファイルに署名しますか？",isPresented:$confirm) {
            Button("署名したコピーを保存") { sign() }
            Button("キャンセル",role:.cancel) { destination = nil }
        } message: {
            Text("作品名「\(title)」と、Koma での編集を示す c2pa.edited を記録します。証明書の情報が公開されます。原本は変更しません。\n\(destination?.path ?? "")")
        }
    }
    private func details(_ r: CredentialReport) -> some View {
        ToolBlock("検証結果") {
            HStack {
                Label(r.signatureOK ? "署名を確認" : "署名未確認",systemImage:r.signatureOK ? "checkmark.circle" : "exclamationmark.circle")
                Spacer()
                Text(r.contentOK ? "内容一致" : "内容の一致を確認できません").foregroundStyle(r.contentOK ? Ink.mark : Ink.warn)
            }
            ToolHint(r.trusted ? "検証ツールで発行元の信頼を確認できました。" : r.consistent ? "署名とファイルは整合しています。発行元の信頼は確認できません。" : "証明情報に問題があるか、検証結果が不十分です。",warning:!r.trusted)
            Text(r.title).fontWeight(.medium).textSelection(.enabled)
            ToolHint([r.issuer,r.algorithm,r.generator].filter { !$0.isEmpty }.joined(separator:"  /  "))
            ToolHint(r.actions.joined(separator:" → "))
            if !r.issues.isEmpty { ToolHint(r.issues.joined(separator:"  /  "),warning:true) }
            Button("検証結果を JSON で保存…") {
                job.perform { try ToolFile.save(JSONEncoder().encode(r),"C2PA-report","json") ?? "" }
            }.buttonStyle(QuietButton()).disabled(job.working)
        }
    }
    private func signing(_ f: URL) -> some View {
        VStack(alignment:.leading,spacing:10) {
            TextField("公開するタイトル",text:$title)
            Picker("アルゴリズム",selection:$method) {
                ForEach(ContentCredential.Algorithm.allCases) { Text($0.rawValue.uppercased()).tag($0) }
            }
            HStack {
                Button("証明書チェーン…") { certificate = ToolFile.choose(["pem","crt","cer"],message:"C2PA 署名用の PEM 証明書チェーンを選びます。") }.buttonStyle(QuietButton())
                Text(certificate?.lastPathComponent ?? "未選択").lineLimit(1)
            }
            HStack {
                Button("対応する秘密鍵…") { key = ToolFile.choose(["pem","key"],message:"自分が管理している署名用の PEM 秘密鍵を選びます。") }.buttonStyle(QuietButton())
                Text(key == nil ? "未選択" : "選択済み").foregroundStyle(Ink.dim)
                Spacer()
                Button("出力先を選択…") {
                    if let url = ToolFile.destination(f.deletingPathExtension().lastPathComponent+"-signed",f.pathExtension.lowercased()) {
                        destination = url; confirm = true
                    }
                }.buttonStyle(QuietButton()).disabled(key == nil || certificate == nil || title.isEmpty)
            }
            ToolHint("自分が編集したファイルにのみ使用してください。秘密鍵を作品やキューには保存しません。署名は発行者の主張を記録します。映像の事実関係は検証できません。")
        }
    }
    private func verify(_ u: URL) {
        result = nil
        job.run("署名と埋め込み情報を検証中") { _ in
            let r = try await ContentCredential.inspect(u)
            try Task.checkCancellation(); result = r
            return ""
        }
    }
    private func sign() {
        guard let file,let destination,let key,let certificate else { return }
        result = nil
        job.run("コピーに署名し、書き出したファイルを再検証中") { _ in
            defer { self.key = nil; self.certificate = nil; self.destination = nil }
            let r = try await ContentCredential.sign(file,to:destination,title:title,certificate:certificate,key:key,algorithm:method)
            result = r; self.file = destination; showSigning = false
            return "「\(destination.lastPathComponent)」を保存しました。"
        }
    }
}
