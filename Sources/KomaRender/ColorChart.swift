import CoreGraphics
import CoreImage
import Foundation
import KomaCore

/// A user-measurable reference, independent of any manufacturer's printed chart.
/// Coordinates describe the four outside corners, in clockwise screen order.
public enum ColorChart {
    public static let columns = 6,rows = 4
    public static let sample:[RGBA] = [
        "392829","8A4D43","D7916D","EEBC91","FFC480","F6D579",
        "393C87","446CBC","66A4DB","348980","42955A","98B45F",
        "99265C","CF393B","E7703D","79528C","7C77C9","93C3B8",
        "191919","424242","6B6B6B","949494","BDBDBD","E6E6E6"
    ].map { RGBA(hex:$0) }
    public struct Result:Sendable {
        public let node:GradeNode
        public let before:Double
        public let after:Double
        public let measured:[RGBA]
    }
    public static func picture(_ colors:[RGBA] = sample) throws -> CGImage {
        guard colors.count == 24 else { throw StudioError("24 色の見本を指定してください。") }
        let size = CGSize(width:1800,height:1200)
        let image = PixelBuffers.draw(1800,1200) { ctx in
            ctx.setFillColor(RGBA(hex:"222222").cgColor);ctx.fill(CGRect(origin:.zero,size:size))
            for (i,c) in colors.enumerated() {
                let x = (i%6)*300, y = (3-i/6)*300
                ctx.setFillColor(c.cgColor);ctx.fill(CGRect(x:x+18,y:y+18,width:264,height:264))
            }
        }
        guard let image,let cg = FrameRenderer.shared.cgImage(image,size:size) else { throw StudioError("カラーチャートを作成できませんでした。") }
        return cg
    }
    public static func read(_ data:Data) throws -> [RGBA] {
        guard data.count < 256*1024,let text = String(data:data,encoding:.utf8) else { throw StudioError("RGB 値を含む UTF-8 の CSV を選んでください。") }
        let lines = text.replacingOccurrences(of:"\u{FEFF}",with:"").split(whereSeparator:\.isNewline)
        var colors = [RGBA]()
        for line in lines {
            let cols = line.split { $0 == "," || $0 == "\t" || $0 == " " }
            if cols.isEmpty { continue }
            if cols.map({ $0.lowercased() }) == ["r","g","b"] { continue }
            let channels = cols.compactMap { Int($0) }
            guard channels.count == 3,cols.count == 3,channels.allSatisfy({(0...255).contains($0)}) else { throw StudioError("1 行に 0〜255 の R、G、B をカンマで区切ります。") }
            colors.append(RGBA(Double(channels[0])/255,Double(channels[1])/255,Double(channels[2])/255))
        }
        guard colors.count == 24 else { throw StudioError("左上から右下へ、6 列 × 4 行の順に 24 色を指定してください。") }
        return colors
    }
    public static func centers(_ shape:Contour) throws -> [CGPoint] {
        let p = shape.points
        guard p.count == 4,p.allSatisfy({(0...1).contains($0.x) && (0...1).contains($0.y)}) else { throw StudioError("四隅を画像の内側に置いてください。") }
        let corners = p.map { SIMD2<Double>($0.x,$0.y) }
        func cross(_ a:SIMD2<Double>,_ b:SIMD2<Double>) -> Double { a.x*b.y-a.y*b.x }
        for i in 0..<4 {
            let a = corners[i],b = corners[(i+1)%4],c = corners[(i+2)%4]
            guard cross(b-a,c-b) > 0.0008 else { throw StudioError("四角が小さすぎるか、辺が交差しています。左上から時計回りに並べてください。") }
        }
        let a = corners[0],b = corners[1],c = corners[2],d = corners[3]
        let x = b-c,y = d-c,z = (a-b)+(c-d)
        let denominator = cross(x,y)
        let g = cross(z,y)/denominator,h = cross(x,z)/denominator
        let u = b*(1+g)-a,v = d*(1+h)-a
        var out = [CGPoint]()
        for i in 0..<24 {
            let s = (Double(i%6)+0.5)/6,t = (Double(i/6)+0.5)/4
            let point = (a+u*s+v*t)/(1+g*s+h*t)
            guard (0...1).contains(point.x),(0...1).contains(point.y) else { throw StudioError("チャートの向きを確認してください。") }
            out.append(CGPoint(x:point.x,y:point.y))
        }
        return out
    }
    public static func calibrate(_ image:CGImage,corners:Contour,target:[RGBA] = sample) throws -> Result {
        let points = try centers(corners)
        let colors = points.compactMap { ColorSampler.color(in:image,at:$0) }
        return try fit(colors,target:target)
    }
    /// Robust affine fit in the same display-referred coordinates as RGB Mixer.
    /// Reweight large residuals to limit the influence of glare or one bad patch.
    public static func fit(_ colors:[RGBA],target:[RGBA]) throws -> Result {
        guard colors.count == 24,target.count == 24 else { throw StudioError("24 色を読み取れるよう四隅を合わせてください。") }
        let inputs = colors.map { [$0.r,$0.g,$0.b,1.0] },goals = target.map { [$0.r,$0.g,$0.b] }
        func rms(_ v:[Double]) -> Double { sqrt(v.reduce(0) { $0+$1*$1 } / Double(max(1,v.count))) }
        func differences(_ rows:[[Double]]) -> [Double] {
            zip(inputs,goals).map { a,b in
                let values = rows.enumerated().map { i,r in zip(r,a).reduce(0.0) { $0+$1.0*$1.1 } - b[i] }
                return rms(values)
            }
        }
        var matrix = [[1.0,0,0,0],[0,1,0,0],[0,0,1,0]]
        let before = rms(differences(matrix))
        var weights = [Double](repeating:1,count:24)
        for pass in 0..<4 {
            var aug = [[Double]](repeating:[Double](repeating:0,count:7),count:4)
            for (i,input) in inputs.enumerated() {
                let row = input+goals[i]
                for a in 0..<4 { for b in 0..<7 { aug[a][b] += weights[i]*input[a]*row[b] } }
            }
            // Tikhonov regularization toward identity, with a small black bias.
            for i in 0..<4 {
                let ridge = i == 3 ? 0.002 : 0.0005
                aug[i][i] += ridge
                if i < 3 { aug[i][4+i] += ridge }
            }
            for j in 0..<4 {
                let best = (j..<4).max { abs(aug[$0][j]) < abs(aug[$1][j]) } ?? j
                aug.swapAt(j,best)
                let pivot = aug[j][j]
                guard abs(pivot) > (pass == 0 ? 0.006 : 0.00001) else { throw StudioError("色の差が足りません。チャートの位置を確認してください。") }
                for k in j..<7 { aug[j][k] /= pivot }
                let pivotRow = aug[j]
                for i in 0..<4 where i != j {
                    let multiplier = aug[i][j]
                    for k in j..<7 { aug[i][k] -= multiplier*pivotRow[k] }
                }
            }
            for i in 0..<3 { for j in 0..<4 { matrix[i][j] = aug[j][4+i] } }
            let errors = differences(matrix), limit = max(0.01,errors.sorted()[12]*1.8)
            weights = errors.map { min(1,limit/max(0.00001,$0)) }
        }
        let after = rms(differences(matrix))
        guard after <= before+0.0001, matrix.joined().allSatisfy({abs($0) < 4}) else {
            throw StudioError("安定した補正を求められません。チャートの向きと照明を確認してください。")
        }
        var n = GradeNode(.channels)
        n.label = "チャート補正"
        func channel(_ j:Int) -> SIMD3<Double> { SIMD3(matrix[j][0],matrix[j][1],matrix[j][2]) }
        n.channels.red = channel(0);n.channels.green = channel(1);n.channels.blue = channel(2)
        n.channels.constant = SIMD3(matrix[0][3],matrix[1][3],matrix[2][3])
        return Result(node:n,before:before,after:after,measured:colors)
    }
}

