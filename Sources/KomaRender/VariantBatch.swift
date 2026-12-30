import Foundation
import KomaCore

/// 版ごとの素材は共有し、編集データと任意の MP4 を出力する。
/// 全行を先に検証し、最後の版が完成した時点でフォルダーを公開する。
public struct VariantBatch: Sendable {
    public let table: VariantTable
    public var movieSize: Int?
    public init(_ table: VariantTable, movieSize: Int? = nil) {
        self.table = table
        self.movieSize = movieSize
    }

    @discardableResult
    public func write(into parent: URL, progress: @escaping @Sendable (Double, String) -> Void = { _,_ in }) async throws -> URL {
        let fm = FileManager.default
        let rows = table.rows
        guard (1...VariantTable.maxRows).contains(rows.count) else {
            throw VariantTable.Issue("1〜\(VariantTable.maxRows) 版ずつ作ってください。")
        }
        var isDirectory: ObjCBool = false
        guard parent.isFileURL, fm.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { throw ProjectCollection.Failure.invalidDestination }

        if let size = movieSize {
            guard [720,1080,2160].contains(size) else { throw VariantTable.Issue("短辺は 720、1080、2160 のいずれかを選んでください。") }
            let inspection = ExportInspection(table.original, ExportSettings())
            if let issue = inspection.issue { throw VariantTable.Issue(issue) }
            if inspection.slots > 0 { throw VariantTable.Issue("空き枠に素材を入れてから MP4 を書き出してください。") }
        }
        for (i,row) in rows.enumerated() {
            try Task.checkCancellation()
            do { _ = try table.project(for: row) }
            catch { throw VariantTable.Issue("\(i+1) 行目　\(error.localizedDescription)") }
        }
        let temp = parent.appendingPathComponent(".koma-versions-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let total = Double(rows.count)
        for (i,row) in rows.enumerated() {
            try Task.checkCancellation()
            let label = "\(i+1) / \(rows.count)　\(row.name)"
            let base = String(format: "%03d ", i+1) + ProjectCollection.clean(row.name)
            let path = temp.appendingPathComponent(base + ".koma")
            progress(Double(i)/total, label)
            let p = try await MediaWork.perform { token in
                try token.check()
                var p = try table.project(for: row)
                p.id = UUID()
                p.createdAt = Date()
                try ProjectFile.save(p, to: path)
                return p
            }
            if let size = movieSize {
                var settings = ExportSettings()
                settings.shortSide = size
                try await Exporter().run(p, settings, to: temp.appendingPathComponent(base + ".mp4")) { f in
                    progress(min(0.999, (Double(i) + f)/total), label)
                }
            }
        }
        let group = ProjectCollection.clean(table.original.name) + "・差し替え版"
        var folder = parent.appendingPathComponent(group, isDirectory: true)
        var suffix = 2
        while fm.fileExists(atPath: folder.path) {
            try Task.checkCancellation()
            folder = parent.appendingPathComponent(group + " " + String(suffix), isDirectory: true)
            suffix += 1
        }
        try Task.checkCancellation()
        try fm.moveItem(at: temp, to: folder)
        progress(1, folder.lastPathComponent)
        return folder
    }
}
