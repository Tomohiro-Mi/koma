import Foundation
import KomaCore

public enum SessionSheet {
    struct Row: Codable {
        let title: String
        let began: Date
        let marks: [Double]
        let file: String
        let fingerprint: MediaFingerprint?
    }
    public static func save(_ list:[SessionTake],in directory:URL) throws {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let rows = try list.map { take in
            let url = take.item.url
            guard url.deletingLastPathComponent().resolvingSymlinksInPath().path == root.path, DeliveryPath.safeName(url.lastPathComponent) else {
                throw StudioError("収録フォルダー内のファイルを指定してください。")
            }
            return Row(title:take.person,began:take.began,marks:take.marks,file:url.lastPathComponent,fingerprint:take.item.fingerprint)
        }
        try JSONEncoder().encode(rows).write(to:root.appendingPathComponent("Session.komarec"),options:.withoutOverwriting)
    }
    public static func read(_ file:URL) async throws -> [SessionTake] {
        guard file.pathExtension.lowercased() == "komarec", try FileIdentity.Stat(file).size < 2*1024*1024 else {
            throw StudioError("収録時に作られた .komarec を選んでください。")
        }
        let root = file.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let list = try JSONDecoder().decode([Row].self,from:Data(contentsOf:file))
        guard (1...64).contains(list.count), Set(list.map(\.file)).count == list.count else { throw StudioError("テイクの数または名前を確認してください。") }
        var result = [SessionTake]()
        for row in list {
            try Task.checkCancellation()
            let url = root.appendingPathComponent(row.file)
            guard DeliveryPath.safeName(row.file),url.path == url.resolvingSymlinksInPath().path,
                  row.title.utf8.count < 1024,abs(row.began.timeIntervalSince1970)<1e11,row.marks.count<=10_000,
                  let m = await MediaImporter.item(url),m.kind != .photo, let e = await AssetStore.shared.load(url.path),
                  row.marks.allSatisfy({ $0 >= 0 && $0 < m.duration }), row.fingerprint?.valid != false,
                  row.fingerprint == nil || row.fingerprint?.sample == m.fingerprint?.sample && row.fingerprint?.bytes == m.fingerprint?.bytes else {
                throw StudioError("「\(row.title.prefix(80))」のファイルを確かめてください。")
            }
            result.append(.init(person:row.title,item:m,began:row.began,tracks:e.streams.count,marks:row.marks))
        }
        return result
    }
}
