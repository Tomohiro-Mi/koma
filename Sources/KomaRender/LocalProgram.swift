import Foundation
import KomaCore

/// Only Koma selects the executable. No shell or project-provided command line
/// is evaluated. A private directory keeps concurrent jobs and diagnostics apart.
enum LocalProgram {
    static func find(_ name:String,override variable:String? = nil,locations:[String] = []) -> URL? {
        var dirs = [String]()
        if let variable,let dir = ProcessInfo.processInfo.environment[variable],dir.hasPrefix("/") { dirs.append(dir) }
        dirs += [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path]
        // Koma.app の中の koma-cli は、同じフォルダーの部品を使う
        if Bundle.main.bundleURL.lastPathComponent == "Helpers" { dirs += [Bundle.main.bundleURL.path] }
        // 配布物の Tools/koma-cli は、隣の Koma.app の部品を使う
        dirs += [Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Koma.app/Contents/Helpers").path]
        dirs += locations + ["/opt/homebrew/bin","/usr/local/bin","/usr/bin"]
        return dirs.lazy.map { URL(fileURLWithPath:$0).appendingPathComponent(name) }.first {
            FileManager.default.isExecutableFile(atPath:$0.path)
        }
    }
    static func workspace<T:Sendable>(_ action:@escaping @Sendable (URL,MediaWork.Cancellation) throws -> T) async throws -> T {
        try await MediaWork.perform { flag in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("koma-work-\(UUID().uuidString)",isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer { try? FileManager.default.removeItem(at:dir) }
            return try action(dir,flag)
        }
    }
    @discardableResult static func run(_ program:URL,args:[String],in folder:URL,flag:MediaWork.Cancellation,
                                       timeout:TimeInterval = 120,environment:[String:String] = [:],watch:(@Sendable ()->Void)? = nil) throws -> String {
        try flag.check()
        guard args.allSatisfy({ $0.utf8.count <= 64000 && !$0.contains("\0") }) else { throw StudioError("指定されたファイル名か引数が正しくありません。") }
        let file = folder.appendingPathComponent(UUID().uuidString+".txt")
        guard FileManager.default.createFile(atPath:file.path,contents:nil) else { throw StudioError("作業フォルダを書き込めません。") }
        defer { try? FileManager.default.removeItem(at:file) }
        let handle = try FileHandle(forWritingTo:file)
        defer { try? handle.close() }
        let process = Process(),finished = DispatchSemaphore(value:0)
        process.executableURL = program
        process.arguments = args
        process.currentDirectoryURL = folder
        process.standardOutput = handle;process.standardError = handle;process.standardInput = FileHandle.nullDevice
        let vars = ProcessInfo.processInfo.environment.filter { ["HOME","PATH","LANG","TMPDIR","LC_CTYPE","USER","DEVELOPER_DIR"].contains($0.key) }
        process.environment = vars.merging(environment) { _,v in v }
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        let end = ProcessInfo.processInfo.systemUptime+timeout
        var poll = 0
        do {
            while finished.wait(timeout:.now()+0.1) == .timedOut {
                try flag.check()
                poll += 1;if poll % 4 == 0 { watch?() }
                if ProcessInfo.processInfo.systemUptime > end { throw StudioError("「\(program.lastPathComponent)」が制限時間を超えました。") }
            }
        } catch {
            if process.isRunning { process.terminate() }
            _ = finished.wait(timeout:.now()+3)
            throw error
        }
        try flag.check()
        let reader = try FileHandle(forReadingFrom:file)
        defer { try? reader.close() }
        let output = String(decoding:try reader.read(upToCount:4*1024*1024) ?? Data(),as:UTF8.self)
        guard process.terminationStatus == 0 else {
            let last = output.split(whereSeparator:\.isNewline).suffix(4).joined(separator:" ")
            throw StudioError("「\(program.lastPathComponent)」で処理できませんでした。\(String(last.suffix(350)))")
        }
        return output
    }
}

