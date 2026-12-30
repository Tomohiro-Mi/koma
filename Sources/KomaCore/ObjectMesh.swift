import Foundation

/// OBJ の位置と法線を、中心を原点・最大半径 1 にしてプロジェクトに内包する。
/// 1 頂点は float4 位置 + float4 法線の 32 バイト。Metal へそのまま渡せる。
public struct ObjectMesh: Codable, Equatable, Sendable {
    public let name: String
    public let vertices: Data
    public private(set) var textureCoordinates:Data?
    public var triangleCount: Int { vertices.count / 96 }
    public static let maxTriangles = 100_000
    public static let maxBytes = 16 * 1024 * 1024
    private typealias V = SIMD3<Float>

    public enum ReadError: LocalizedError {
        case invalid(Int), tooLarge, empty
        public var errorDescription: String? {
            switch self {
            case .invalid(let line): "OBJ の \(line) 行目に不正な座標または頂点番号があります。"
            case .tooLarge: "OBJ は 16 MB、三角形 10 万枚までです。ポリゴンを減らして読み込んでください。"
            case .empty: "面のある OBJ が必要です。頂点や線だけのファイルは読み込めません。"
            }
        }
    }

    public init(url: URL) throws {
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > Self.maxBytes { throw ReadError.tooLarge }
        try self.init(data: Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
    }

    public init(data: Data, name: String) throws {
        guard data.count <= Self.maxBytes else { throw ReadError.tooLarge }
        self.name = String(name.prefix(100))
        var points: [V] = [], normals: [V] = []
        var result: [SIMD4<Float>] = []
        var uv = [SIMD2<Float>](), uvOutput = [SIMD2<Float>]()
        var textured = false
        var low = V(repeating: Float.greatestFiniteMagnitude), high = -low
        func length(_ v: V) -> Float { (v.x*v.x + v.y*v.y + v.z*v.z).squareRoot() }
        func normalized(_ v: V) -> V { v / max(1e-18, length(v)) }
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\u{FEFF}", with: "")
        for (row, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let fields = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
            guard let tag = fields.first else { continue }
            func index(_ s: Substring, _ count: Int) throws -> Int {
                guard let v = Int(s), v != 0, v <= count, v >= -count else { throw ReadError.invalid(row + 1) }
                return v < 0 ? count + v : v - 1
            }
            if tag == "vt" {
                guard fields.count >= 3,let u = Float(fields[1]),let v = Float(fields[2]),abs(u) < 1e5,abs(v) < 1e5 else { throw ReadError.invalid(row+1) }
                uv.append(SIMD2(u,1-v))
            } else if tag == "v" || tag == "vn" {
                guard fields.count >= 4, let x = Float(fields[1]), let y = Float(fields[2]), let z = Float(fields[3]),
                      x.isFinite, y.isFinite, z.isFinite, max(abs(x), abs(y), abs(z)) < 1e8 else { throw ReadError.invalid(row + 1) }
                let p = V(x,y,z)
                if tag == "vn" { normals.append(normalized(p)) }
                else { points.append(p) }
            } else if tag == "f" {
                guard fields.count >= 4 else { throw ReadError.invalid(row + 1) }
                guard result.count / 6 + fields.count - 3 <= Self.maxTriangles else { throw ReadError.tooLarge }
                let face: [(V, V?,SIMD2<Float>?)] = try fields.dropFirst().map { s in
                    let part = s.split(separator: "/", omittingEmptySubsequences: false)
                    guard let first = part.first else { throw ReadError.invalid(row + 1) }
                    let p = points[try index(first, points.count)]
                    let n = part.count >= 3 && !part[2].isEmpty ? normals[try index(part[2], normals.count)] : nil
                    let coord = part.count >= 2 && !part[1].isEmpty && !uv.isEmpty ? uv[try index(part[1],uv.count)] : nil
                    return (p, n, coord)
                }
                // 三角形・四角形・凸多角形を扇状に分ける。
                for i in 2..<face.count {
                    let a = face[0], b = face[i-1], c = face[i]
                    let u = b.0 - a.0, v = c.0 - a.0
                    let n = V(u.y*v.z - u.z*v.y, u.z*v.x - u.x*v.z, u.x*v.y - u.y*v.x)
                    guard length(n) > 1e-18 else { continue }
                    let normal = normalized(n)
                    for (p, vn, coord) in [a, b, c] {
                        if coord != nil { textured = true }; uvOutput.append(coord ?? .zero)
                        for k in 0..<3 { low[k] = min(low[k], p[k]); high[k] = max(high[k], p[k]) }
                        result.append(SIMD4(p, 1))
                        result.append(SIMD4(vn.flatMap { length($0) > 0.5 ? $0 : nil } ?? normal, 0))
                    }
                }
            }
        }
        guard !result.isEmpty else { throw ReadError.empty }
        let center = SIMD4((low + high) * 0.5, 0)
        var radius: Float = 1e-12
        for i in stride(from: 0, to: result.count, by: 2) {
            result[i] -= center
            radius = max(radius, length(V(result[i].x, result[i].y, result[i].z)))
        }
        for i in stride(from: 0, to: result.count, by: 2) {
            result[i] /= radius
            result[i].w = 1
        }
        vertices = result.withUnsafeBytes { Data($0) }
        if textured { textureCoordinates = uvOutput.withUnsafeBytes { Data($0) } }
    }

    /// Normalized triangle soup produced by a model importer or text extrusion.
    public init(name:String, packed:[SIMD4<Float>], uv:[SIMD2<Float>]? = nil) throws {
        self.name = String(name.prefix(100))
        vertices = packed.withUnsafeBytes { Data($0) }
        textureCoordinates = uv?.withUnsafeBytes { Data($0) }
        try validate()
    }
    private enum CodingKeys: CodingKey { case name, vertices, textureCoordinates }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        vertices = try c.decode(Data.self, forKey: .vertices)
        textureCoordinates = try c.decodeIfPresent(Data.self,forKey:.textureCoordinates)
        try validate()
    }
    private func validate() throws {
        if let uv = textureCoordinates {
            guard uv.count == vertices.count/4, uv.withUnsafeBytes({ data in
                stride(from:0,to:data.count,by:4).allSatisfy { abs(data.loadUnaligned(fromByteOffset:$0,as:Float.self)) <= 100001 }
            }) else { throw ReadError.invalid(0) }
        }
        guard !vertices.isEmpty, vertices.count % 96 == 0, vertices.count / 96 <= Self.maxTriangles,
              vertices.withUnsafeBytes({ bytes in
                  stride(from: 0, to: bytes.count, by: 4).allSatisfy { abs(bytes.loadUnaligned(fromByteOffset: $0, as: Float.self)) <= 1.01 }
              }) else { throw ReadError.invalid(0) }
    }
}
