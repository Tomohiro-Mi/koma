import Foundation
import KomaCore

/// 単位半径に近い座標で三角形を生成する。物体ごとに初回だけ GPU に転送する。
enum MeshGeometry {
    typealias V = SIMD3<Float>
    typealias Vertex = (V, V)

    private static func unit(_ v: V) -> V {
        v / max(1e-8, (v.x*v.x + v.y*v.y + v.z*v.z).squareRoot())
    }
    private static func cross(_ a: V, _ b: V) -> V {
        V(a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x)
    }
    static func vertices(_ kind: Model3D.Kind) -> [SIMD4<Float>] {
        var out: [SIMD4<Float>] = []
        func vertex(_ a: Vertex) { out.append(.init(a.0, 1)); out.append(.init(a.1, 0)) }
        func face(_ a: V, _ b: V, _ c: V) {
            let n = unit(cross(b - a, c - a))
            vertex((a, n)); vertex((b, n)); vertex((c, n))
        }
        func grid(_ columns: Int, _ rows: Int, _ point: (Float, Float) -> Vertex) {
            var previous: [Vertex] = []
            for i in 0...rows {
                let row = (0...columns).map { j in point(Float(j) / Float(columns), Float(i) / Float(rows)) }
                if i > 0 {
                    for j in 0..<columns {
                        vertex(previous[j]); vertex(previous[j+1]); vertex(row[j])
                        vertex(row[j]); vertex(previous[j+1]); vertex(row[j+1])
                    }
                }
                previous = row
            }
        }
        let tau = Float.pi * 2
        switch kind {
        case .sphere:
            grid(84, 48) { u, v in
                let a = u * tau, b = (v - 0.5) * Float.pi
                let n = V(cos(a) * cos(b), sin(b), sin(a) * cos(b))
                return (n * 0.9, n)
            }
        case .cube:
            // ベベルを持つ六面。辺の近くで分割を細かくし、ハイライトを滑らかにする。
            for axis in 0..<3 { for side: Float in [-1, 1] {
                grid(18, 18) { u, v in
                    var p = V.zero
                    p[axis] = 0.68 * side
                    p[(axis + 1) % 3] = -cos(Float.pi * u) * 0.68
                    p[(axis + 2) % 3] = -cos(Float.pi * v) * 0.68
                    var inner = p
                    for k in 0..<3 { inner[k] = p[k].clamped(to: -0.585...0.585) }
                    let n = unit(p - inner)
                    return (inner + n * 0.095, n)
                }
            } }
        case .torus:
            grid(112, 44) { u, v in
                let a = u * tau, b = v * tau
                let n = V(cos(a) * cos(b), sin(a) * cos(b), sin(b))
                return (V(cos(a), sin(a), 0) * 0.71 + n * 0.26, n)
            }
        case .knot:
            func center(_ t: Float) -> V {
                let r: Float = 0.56 + 0.23 * cos(3 * t)
                return V(r * cos(2 * t), r * sin(2 * t), 0.32 * sin(3 * t))
            }
            grid(216, 32) { u, v in
                let t = u * tau, a = v * tau
                let tangent = unit(center(t + 0.001) - center(t - 0.001))
                let side = unit(cross(tangent, V(0,0,1)))
                let n = side * cos(a) + cross(tangent, side) * sin(a)
                return (center(t) + n * 0.145, n)
            }
        case .cone, .cylinder:
            let cone = kind == .cone
            grid(96, 1) { u, v in
                let a = u * tau, r: Float = cone ? (1 - v) * 0.8 : 0.66
                return (V(cos(a)*r, (v - 0.5)*1.56, sin(a)*r), unit(V(cos(a), cone ? 0.8 / 1.56 : 0, sin(a))))
            }
            for i in 0..<96 {
                let a = Float(i) * tau / 96, b = Float(i+1) * tau / 96
                let r: Float = cone ? 0.8 : 0.66
                for s: Float in (cone ? [-1] : [-1,1]) {
                    let y: Float = s * 0.78
                    face(V(0,y,0), V(r*cos(a),y,r*sin(a)), V(r*cos(b),y,r*sin(b)))
                }
            }
        case .diamond:
            let n = 9
            func point(_ i: Int, _ y: Float, _ radius: Float, _ phase: Float = 0) -> V {
                let a = (Float(i) + phase) * tau / Float(n)
                return V(radius*cos(a), y, radius*sin(a))
            }
            for i in 0..<n {
                let a = point(i, 0.20, 1), b = point(i+1, 0.20, 1)
                let c = point(i, 0.62, 0.6, 0.5), d = point(i+1, 0.62, 0.6, 0.5)
                face(a, b, V(0,-0.96,0)); face(a,b,c); face(c,d,b); face(c,d,V(0,0.62,0))
            }
        case .obj: break
        }
        return out
    }
}
