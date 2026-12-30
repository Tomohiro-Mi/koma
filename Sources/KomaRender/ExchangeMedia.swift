import Foundation
import KomaCore

public enum ExchangeFiles {
    public static func load(_ url: URL, fps: FrameRate) throws -> EditDocument {
        let actual = url.pathExtension.lowercased() == "fcpxmld" ? url.appendingPathComponent("Info.fcpxml") : url
        guard let format = EditDocument.Format(rawValue:actual.pathExtension.lowercased()) else { throw StudioError("FCPXML・OTIO・EDL を選んでください。") }
        let data = try Data(contentsOf:actual, options:.mappedIfSafe)
        return try EditDocument.read(data, format:format, folder:actual.deletingLastPathComponent(),fps:fps)
    }

    /// 再接続先が指定された場合はそのフォルダーの直下を優先。URL が指すディレクトリの全探索を防ぐ。
    public static func conform(_ document: EditDocument, relink: URL? = nil) async throws -> Project {
        let paths = document.paths
        var known = [String:MediaItem]()
        var files = [String:MediaItem]()
        for path in paths {
            try Task.checkCancellation()
            let original = URL(fileURLWithPath:path)
            let local = relink?.appendingPathComponent(original.lastPathComponent)
            let u = (try? local?.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true ? local! : original
            guard u.isFileURL, (try? u.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true, MediaImporter.kind(u) != nil else { continue }
            if let m = files[u.path] { known[path] = m }
            else if let m = await MediaImporter.item(u) { known[path] = m; files[u.path] = m }
        }
        return try document.project(matching:known)
    }

    /// コマンドは既存の出力を上書きしない。画面は保存ダイアログで確認した種類だけを更新する。
    public static func write(_ data:Data,to url:URL,extension ext:String,replace:Bool = false) throws {
        guard url.isFileURL, !url.hasDirectoryPath, url.pathExtension.lowercased() == ext,
              url.resolvingSymlinksInPath().pathExtension.lowercased() == ext,
              (try? url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw StudioError(".\(ext) のファイル名で新しい場所に保存してください。")
        }
        if replace { try data.write(to:url,options:.atomic) }
        else { try data.write(to:url,options:.withoutOverwriting) }
    }
}
