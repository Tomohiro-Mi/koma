import Foundation
import KomaCore

public enum OpenColor {
    public static let studio = "ocio://studio-config-v4.0.0_aces-v2.0_ocio-v2.5"
    public static let legacy = "ocio://studio-config-v2.2.0_aces-v1.3_ocio-v2.4"
    public struct Config:Sendable {
        public let identifier:String
        public let displays:[String]
        public let views:[String:[String]]
        public let spaces:[String]
        public let looks:[String]
        public let version:String
    }
    private static func tool(_ name:String) throws -> URL {
        guard let url = LocalProgram.find(name,override:"KOMA_OCIO_DIR") else {
            throw StudioError("OpenColorIO の \(name) が見つかりません。配布版か OpenColorIO 2.5 以降を利用してください。")
        }
        return url
    }
    public static func inspect(_ name:String = studio) async throws -> Config {
        guard name == studio || name == legacy || (name.hasPrefix("/") && FileManager.default.isReadableFile(atPath:name)) else {
            throw StudioError("ローカルの OCIO 設定を選択してください。")
        }
        return try await LocalProgram.workspace { dir,flag in
            let result = try LocalProgram.run(tool("ociocheck"),args:["--iconfig",name],in:dir,flag:flag)
            var group = "",version = "",displays = [String](),views = [String:[String]](),spaces = [String](),looks = [String]()
            for raw in result.split(whereSeparator:\.isNewline) {
                let line = raw.trimmingCharacters(in:.whitespaces)
                if line.hasPrefix("OpenColorIO Library Version:") { version = line.components(separatedBy:": ").last ?? "" }
                if line.hasPrefix("**") { group = line;continue }
                if group.contains("(Display, View)"),line.first == "(",line.last == ")" {
                    let both = String(line.dropFirst().dropLast())
                    guard let sep = both.range(of:", ") else { continue }
                    let display = String(both[..<sep.lowerBound]),view = String(both[sep.upperBound...])
                    if views[display] == nil { displays.append(display) }
                    views[display,default:[]].append(view)
                } else if group == "** ColorSpaces **" { spaces.append(line) }
                else if group == "** Looks **",line != "none" { looks.append(line) }
            }
            guard !spaces.isEmpty else { throw StudioError("設定に利用可能な色空間がありません。") }
            return Config(identifier:name,displays:displays,views:views,spaces:spaces,looks:looks,version:version)
        }
    }
    public static func bake(_ config:Config,from space:String,display:String,view:String,outputSpace:String? = nil,
                            look:String = "",dimension:Int = 33) async throws -> ColorTable {
        guard config.spaces.contains(space),look.isEmpty || config.looks.contains(look),[17,33,64].contains(dimension) else {
            throw StudioError("OCIO の入力と格子数を選び直してください。")
        }
        var flags = ["--iconfig",config.identifier,"--inputspace",space]
        let target:String
        if let outputSpace {
            guard config.spaces.contains(outputSpace) else { throw StudioError("出力色空間を確認してください。") }
            flags += ["--outputspace",outputSpace];target = outputSpace
        } else {
            guard config.views[display]?.contains(view) == true else { throw StudioError("表示装置と表示変換の組み合わせを選択してください。") }
            flags += ["--displayview",display,view];target = "\(display) / \(view)"
        }
        if !look.isEmpty { flags += ["--looks",look] }
        let id = config.identifier.hasPrefix("/") ? URL(fileURLWithPath:config.identifier).lastPathComponent : config.identifier
        return try await bake(flags,title:"\(space) → \(target)",info:"OCIO \(config.version) · \(id) · \(look)",n:dimension)
    }
    public static func file(_ url:URL,inverse:Bool = false,dimension:Int = 33) async throws -> ColorTable {
        guard url.isFileURL,FileManager.default.isReadableFile(atPath:url.path),[17,33,64].contains(dimension) else {
            throw StudioError("ローカルの LUT を選択してください。")
        }
        return try await bake([inverse ? "--invlut" : "--lut",url.path],title:url.lastPathComponent+(inverse ? " 逆変換" : ""),info:"OCIO",n:dimension)
    }
    private static func bake(_ flags:[String],title:String,info:String,n:Int) async throws -> ColorTable {
        try await LocalProgram.workspace { dir,flag in
            let out = dir.appendingPathComponent("output.cube")
            try LocalProgram.run(tool("ociobakelut"),args:flags+["--format","resolve_cube","--cubesize",String(n),out.path],in:dir,flag:flag)
            let result = try LookExchange.table(Data(contentsOf:out),name:title,source:info)
            try flag.check()
            return result
        }
    }
}

