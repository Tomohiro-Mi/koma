import Foundation
import KomaCore

/// The report separates the asset binding, the signature, and the issuer's trust.
/// No external assertion retrieval, timestamp service or trust-list update.
public struct CredentialReport: Sendable, Codable, Equatable {
    public let title: String
    public let issuer: String
    public let algorithm: String
    public let generator: String
    public let actions: [String]
    public let status: String
    public let success: [String]
    public let issues: [String]
    public var signatureOK: Bool { success.contains("claimSignature.validated") }
    public var contentOK: Bool {
        success.contains { ["assertion.dataHash.match","assertion.bmffHash.match","assertion.boxesHash.match","assertion.collectionHash.match"].contains($0) }
    }
    public var trusted: Bool { status == "Trusted" && issues.isEmpty && signatureOK && contentOK }
    public var consistent: Bool { contentOK && signatureOK && status != "Invalid" && issues.allSatisfy { $0 == "signingCredential.untrusted" } }
    static func parse(_ output:String) throws -> Self {
        guard let a = output.firstIndex(of:"{"),let b = output.lastIndex(of:"}"),a < b,
              let obj = try JSONSerialization.jsonObject(with:Data(output[a...b].utf8)) as? [String:Any],
              let active = obj["active_manifest"] as? String,
              let manifests = obj["manifests"] as? [String:[String:Any]],let entry = manifests[active],
              let results = obj["validation_results"] as? [String:Any],let report = results["activeManifest"] as? [String:Any] else {
            throw StudioError("検証結果を取得できません。証明情報が含まれるか確認してください。")
        }
        func codes(_ value:Any?) -> [String] { (value as? [[String:Any]] ?? []).compactMap { $0["code"] as? String } }
        let sig = entry["signature_info"] as? [String:Any] ?? [:]
        let makers = entry["claim_generator_info"] as? [[String:Any]] ?? []
        var actions = [String]()
        for item in entry["assertions"] as? [[String:Any]] ?? [] {
            guard (item["label"] as? String)?.hasPrefix("c2pa.actions") == true,
                  let data = item["data"] as? [String:Any],let list = data["actions"] as? [[String:Any]] else { continue }
            actions += list.compactMap { $0["action"] as? String }
        }
        return Self(title:entry["title"] as? String ?? "",issuer:sig["issuer"] as? String ?? "",
                    algorithm:sig["alg"] as? String ?? "",generator:makers.compactMap { $0["name"] as? String }.joined(separator:", "),
                    actions:actions,status:obj["validation_state"] as? String ?? "Unknown",
                    success:Array(Set(codes(report["success"]))).sorted(),
                    issues:Array(Set(codes(report["failure"])+codes(obj["validation_status"]))).sorted())
    }
}

public enum ContentCredential {
    public enum Algorithm: String, Sendable, CaseIterable, Identifiable {
        case es256,es384,es512,ps256,ps384,ps512,ed25519
        public var id: String { rawValue }
    }
    public static let extensions = ["mp4","mov","m4a","jpg","jpeg","png","webp","wav","mp3","gif","tif","tiff","avif","heic"]
    private static let sandbox = URL(fileURLWithPath:"/usr/bin/sandbox-exec")
    private static var program: URL? { LocalProgram.find("c2patool",override:"KOMA_C2PA_DIR") }
    public static var available: Bool { program != nil && FileManager.default.isExecutableFile(atPath:sandbox.path) }
    private static func prepare(_ root:URL) throws -> URL {
        guard let exe = program,available else { throw StudioError("この環境では c2patool のオフライン実行ができません。") }
        let settings = #"{"version":1,"core":{"allowed_network_hosts":[],"decode_identity_assertions":false},"verify":{"remote_manifest_fetch":false,"ocsp_fetch":false,"verify_trust":true,"verify_after_reading":true,"verify_after_sign":true},"builder":{"thumbnail":{"enabled":false},"certificate_status_fetch":null}}"#
        try Data(settings.utf8).write(to:root.appendingPathComponent("settings.json"),options:.withoutOverwriting)
        return exe
    }
    private static func run(_ exe:URL,_ asset:URL,root:URL,flag:MediaWork.Cancellation,args:[String] = []) throws -> String {
        let command = ["-p","(version 1)(allow default)(deny network*)",exe.path,asset.path,"--settings","settings.json"] + args
        do {
            return try LocalProgram.run(sandbox,args:command,in:root,flag:flag,timeout:7200,
                                        environment:["HOME":root.path,"TMPDIR":root.path,"XDG_CONFIG_HOME":root.path])
        } catch is CancellationError { throw CancellationError() }
        catch {
            if error.localizedDescription.contains("No claim found") {
                throw StudioError("読み取れる C2PA 情報がありません。")
            }
            throw StudioError(args.isEmpty ? "検証を完了できません。形式と埋め込み情報を確認してください。" :
                "署名に失敗しました。証明書と秘密鍵の組・アルゴリズム・対象形式を確認してください。")
        }
    }
    public static func inspect(_ asset:URL) async throws -> CredentialReport {
        try await LocalProgram.workspace { root,flag in
            let original = try FileIdentity.Stat(asset)
            let exe = try prepare(root)
            let report = try CredentialReport.parse(run(exe,asset,root:root,flag:flag))
            try original.recheck(asset)
            return report
        }
    }
    /// Explicit, one-shot signing. The signing key never goes in the project, job, command line or manifest JSON.
    public static func sign(_ input:URL,to output:URL,title:String,certificate:URL,key:URL,algorithm:Algorithm) async throws -> CredentialReport {
        let ext = input.pathExtension.lowercased()
        guard extensions.contains(ext), output.pathExtension.lowercased() == ext, !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              title.utf8.count < 4096, key != certificate, key != input,certificate != input else {
            throw StudioError("タイトル・証明書・秘密鍵と、入力と同じ拡張子の新しい出力先を確認してください。")
        }
        let stage = try DeliveryPath.prepare(output,directory:false)
        defer { try? FileManager.default.removeItem(at:stage) }
        let report = try await LocalProgram.workspace { root,flag in
            let source = try FileIdentity.Stat(input)
            let cert = try FileIdentity.Stat(certificate),secret = try FileIdentity.Stat(key)
            guard (1...4*1024*1024).contains(cert.size), (1...1024*1024).contains(secret.size) else { throw StudioError("証明書または鍵のファイルサイズが不正です。") }
            let exe = try prepare(root)
            let fm = FileManager.default
            try fm.createSymbolicLink(at:root.appendingPathComponent("chain.pem"),withDestinationURL:certificate)
            try fm.createSymbolicLink(at:root.appendingPathComponent("signing.pem"),withDestinationURL:key)
            let info: [String:Any] = [
                "claim_version":2,"claim_generator_info":[["name":"Koma","version":"3.1.0"]],"title":title,
                "alg":algorithm.rawValue,"sign_cert":"chain.pem","private_key":"signing.pem",
                "assertions":[["label":"c2pa.actions.v2","data":["actions":[["action":"c2pa.edited"]]]]]
            ]
            try JSONSerialization.data(withJSONObject:info).write(to:root.appendingPathComponent("claim.json"),options:.withoutOverwriting)
            _ = try run(exe,input,root:root,flag:flag,args:["-m","claim.json","-o",stage.path])
            try source.recheck(input); try cert.recheck(certificate); try secret.recheck(key)
            let result = try CredentialReport.parse(run(exe,stage,root:root,flag:flag))
            guard result.consistent,result.title == title,result.generator.contains("Koma"),
                  result.algorithm.lowercased() == algorithm.rawValue,result.actions.contains("c2pa.edited") else {
                throw StudioError("署名後の再検証に失敗したため、出力を確定しませんでした。")
            }
            try flag.check()
            return result
        }
        try DeliveryPath.finish(stage,to:output)
        return report
    }
}
