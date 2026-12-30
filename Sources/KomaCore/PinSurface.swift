import Foundation
import simd

public extension PinMesh {
    struct Surface:Sendable {
        /// Destination x,y and original texture u,v, all top-left normalized.
        public var vertices:[SIMD4<Float>]
        public var indices:[UInt32]
        public let columns,rows:Int
    }
    private struct Resolved {
        let p,q:SIMD2<Double>
        let weight:Double
        let rotation:SIMD2<Double>
        let z:Double
    }
    func surface(size:CGSize,time:Double,quality:Int? = nil) -> Surface {
        typealias V = SIMD2<Double>
        let length = max(1,min(size.width,size.height))
        let ratio = V(size.width/length,size.height/length)
        let n = (quality ?? density).clamped(to:6...135)
        let dx = mode == .grid ? max(1,columns):1,dy = mode == .grid ? max(1,rows):1
        let w = min(220/dx,max(1,Int((Double(n)*ratio.x/Double(dx)).rounded())))*dx
        let h = min(220/dy,max(1,Int((Double(n)*ratio.y/Double(dy)).rounded())))*dy
        let strength = strength.sample(time).clamped(to:-1...2)
        var resolved = [Resolved]()
        var sorted = false
        for pin in pins {
            let angle = pin.angle.sample(time)*Double.pi/180
            let rotation = V(cos(angle),sin(angle))*pin.scale.sample(time)
            let z = pin.front.sample(time)
            if z != 0 { sorted = true }
            resolved.append(Resolved(p:V(pin.x,pin.y)*ratio,q:pin.position(time)*ratio,
                                     weight:pin.weight,rotation:rotation,z:z))
        }
        if mode != .grid && fixedEdges {
            for i in 0..<5 { for j in 0..<5 where i == 0 || i == 4 || j == 0 || j == 4 {
                let p = V(Double(i)*0.25,Double(j)*0.25)*ratio
                resolved.append(Resolved(p:p,q:p,weight:0.32,rotation:V(1,0),z:0))
            } }
        }
        @inline(__always) func cross(_ a:V,_ b:V)->Double { a.x*b.y-a.y*b.x }
        @inline(__always) func turn(_ q:V,_ v:V)->V {
            V(q.x*v.x-q.y*v.y,q.y*v.x+q.x*v.y)
        }
        // Moving least squares. Normalize a local Procrustes solution to a
        // proper rotation so bending does not shrink the limb between pins.
        func deform(_ xy:V)->(V,Double) {
            if fixedEdges && (xy.x <= 0 || xy.y <= 0 || xy.x >= 1 || xy.y >= 1) { return (xy,0) }
            let x = xy*ratio
            var a = V.zero,b = V.zero,ab = V.zero,spin = V.zero
            var mass = 0.0,z = 0.0
            for v in resolved {
                let d = x-v.p
                let dist = simd_length_squared(d)
                if dist<1e-15 { return (v.q/ratio,v.z) }
                let k = falloff == 1 ? v.weight/dist:v.weight*pow(max(1e-14,dist),-falloff)
                mass += k;a += v.p*k;b += v.q*k
                ab += V(simd_dot(v.p,v.q),cross(v.p,v.q))*k
                spin += (turn(v.rotation,d)-d)*k
                z += v.z*k
            }
            if mass<=1e-16 { return (xy,0) }
            a /= mass;b /= mass
            let p = x-a
            let coeff = ab/mass-V(simd_dot(a,b),cross(a,b))
            let r = mode == .rigid && simd_length_squared(coeff)>1e-20 ? simd_normalize(coeff):V(1,0)
            let mapped = (b+turn(r,p)+spin/mass)/ratio
            let edge = min(xy.x,1-xy.x,xy.y,1-xy.y)
            let t = fixedEdges ? (edge*18).clamped(to:0...1):1
            return (xy+(mapped-xy)*(t*t*(3-2*t)),z/mass)
        }
        func weights(_ x:Double)->SIMD4<Double> {
            let y = x*x,z = y*x
            return 0.5*SIMD4(-x+2*y-z,2-5*y+3*z,x+4*y-3*z,z-y)
        }
        func lattice(_ xy:V)->(V,Double) {
            guard resolved.count == (columns+1)*(rows+1) else { return (xy,0) }
            let x = xy.x*Double(columns),y = xy.y*Double(rows)
            let i = min(columns-1,Int(x)),j = min(rows-1,Int(y))
            let a = weights(x-Double(i)),b = weights(y-Double(j))
            var offset = V.zero,z = 0.0
            for v in 0...3 { for u in 0...3 {
                let k = (v+j-1).clamped(to:0...rows)*(columns+1)+(u+i-1).clamped(to:0...columns)
                let p = resolved[k],f = a[u]*b[v]
                offset += (p.q-p.p)*f
                z += p.z*f
            } }
            return (xy+offset/ratio,z)
        }
        var vertices = [SIMD4<Float>](),depth = [Double]()
        vertices.reserveCapacity((w+1)*(h+1));depth.reserveCapacity((w+1)*(h+1))
        for j in 0...h { for i in 0...w {
            let uv = V(Double(i)/Double(w),Double(j)/Double(h))
            let (to,z) = mode == .grid ? lattice(uv):deform(uv)
            let pt = uv+(to-uv)*strength
            vertices.append(SIMD4(Float(pt.x),Float(pt.y),Float(uv.x),Float(uv.y)));depth.append(z)
        } }
        var triangles = [(Double,UInt32,UInt32,UInt32)]()
        triangles.reserveCapacity(w*h*2)
        func triangle(_ a:Int,_ b:Int,_ c:Int) {
            triangles.append((depth[a]+depth[b]+depth[c],UInt32(a),UInt32(b),UInt32(c)))
        }
        for j in 0..<h { for i in 0..<w {
            let a = j*(w+1)+i,b = a+1,c = a+w+1,d = c+1
            if (i+j)%2 == 0 { triangle(a,b,d);triangle(a,d,c) }
            else { triangle(a,b,c);triangle(c,b,d) }
        } }
        if sorted { triangles.sort { $0.0 < $1.0 } }
        var elements = [UInt32]();elements.reserveCapacity(w*h*6)
        for s in triangles { elements.append(s.1);elements.append(s.2);elements.append(s.3) }
        return Surface(vertices:vertices,indices:elements,columns:w,rows:h)
    }
}

