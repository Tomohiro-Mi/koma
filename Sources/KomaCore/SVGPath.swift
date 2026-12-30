import Foundation
import CoreGraphics

struct SVGNumbers {
    var data:[UInt8]
    var i = 0
    init(_ text:String) { data = Array(text.utf8) }
    static var malformed:StudioError { StudioError("SVG の座標、パスまたは変形の数値が正しくありません。") }
    var head:UInt8 { i < data.count ? data[i] : 0 }
    var digit:Bool { head >= 48 && head <= 57 }
    mutating func skip() { while head == 32 || head == 44 || head == 13 || head == 10 || head == 9 { i += 1 } }
    mutating func flag() throws -> Bool {
        skip();guard head == 48 || head == 49 else { throw Self.malformed }
        i += 1;return data[i-1] == 49
    }
    mutating func number() throws -> Double {
        skip();let start = i
        if head == 43 || head == 45 { i += 1 }
        while digit { i += 1 }
        if head == 46 { i += 1;while digit { i += 1 } }
        if head == 69 || head == 101 {
            i += 1;if head == 43 || head == 45 { i += 1 }
            while digit { i += 1 }
        }
        guard i > start,i-start < 80,let n = Double(String(decoding:data[start..<i],as:UTF8.self)),abs(n) <= 1e9 else { throw Self.malformed }
        return n
    }
    static func list(_ text:String) throws -> [Double] {
        var scanner = Self(text), values = [Double]()
        scanner.skip()
        while scanner.i < scanner.data.count {
            guard values.count < 65536 else { throw Self.malformed }
            values.append(try scanner.number()); scanner.skip()
        }
        return values
    }
    mutating func pair(_ origin:CGPoint) throws -> CGPoint { try CGPoint(x:number()+origin.x,y:number()+origin.y) }

    mutating func paths() throws -> [VectorSubpath] {
        var paths = [VectorSubpath](), knots = [CurveKnot]()
        var last = CGPoint.zero,first = CGPoint.zero, qPrev:CGPoint?, cPrev:CGPoint?
        var active:Character?,segments = 0
        func finish(_ close:Bool) {
            if knots.count > 1 {
                if close && knots.count > 2,let end = knots.last,hypot(end.x-first.x,end.y-first.y) < 1e-8 {
                    knots[0].inX = end.inX;knots[0].inY = end.inY;knots.removeLast()
                }
                paths.append(VectorSubpath(knots,closed:close))
            }
            knots = []
        }
        func cubic(_ a:CGPoint,_ b:CGPoint,_ p:CGPoint) {
            let j = knots.count-1
            knots[j].outX = a.x-last.x;knots[j].outY = a.y-last.y
            var k = CurveKnot(p.x,p.y);k.inX = b.x-p.x;k.inY = b.y-p.y
            knots.append(k); last = p
        }
        func reflect(_ p:CGPoint?) -> CGPoint {
            guard let p else { return last }
            return CGPoint(x:last.x*2-p.x,y:last.y*2-p.y)
        }
        func third(_ p:CGPoint,_ v:CGPoint) -> CGPoint { .init(x:(p.x+v.x*2)/3,y:(p.y+v.y*2)/3) }
        func line(_ end:CGPoint) { knots.append(CurveKnot(end.x,end.y));last = end }
        while true {
            skip(); if i == data.count { break }
            segments += 1;guard segments <= 65536 else { throw Self.malformed }
            if (65...90).contains(head) || (97...122).contains(head) { active = Character(UnicodeScalar(head)); i += 1 }
            guard let op = active else { throw Self.malformed }
            let origin = op.isLowercase ? last : CGPoint.zero,code = op.uppercased()
            if code != "M" && knots.isEmpty {
                guard !paths.isEmpty && code != "Z" else { throw Self.malformed }
                knots = [CurveKnot(last.x,last.y)];first = last
            }
            var nextQ:CGPoint?,nextC:CGPoint?
            switch code {
            case "M":
                finish(false);first = try pair(origin);line(first);active = op.isLowercase ? "l" : "L"
            case "L":line(try pair(origin))
            case "H":line(CGPoint(x:try number()+origin.x,y:last.y))
            case "V":line(CGPoint(x:last.x,y:try number()+origin.y))
            case "C","S":
                let a = code == "C" ? try pair(origin) : reflect(cPrev)
                let b = try pair(origin),end = try pair(origin); cubic(a,b,end);nextC = b
            case "Q","T":
                let a = code == "Q" ? try pair(origin) : reflect(qPrev)
                let b = try pair(origin);cubic(third(last,a),third(b,a),b);nextQ = a
            case "A":
                let x = try number(),y = try number(),angle = try number(),large = try flag(),sweep = try flag(),end = try pair(origin)
                if x == 0 || y == 0 { line(end) }
                else if last != end {
                    try Self.arc(last,end,x,y,angle,large,sweep,cubic)
                }
            case "Z":finish(true);last = first;active = nil
            default:throw StudioError("この SVG のパス命令「\(op)」は読み込めません。")
            }
            cPrev = nextC;qPrev = nextQ
        }
        finish(false);return paths
    }
    /// SVG endpoint form to a rotated ellipse, split into at most four cubics.
    /// https://www.w3.org/TR/SVG2/implnote.html#ArcConversionEndpointToCenter
    private static func arc(_ p:CGPoint,_ q:CGPoint,_ rx:Double,_ ry:Double,_ degrees:Double,_ large:Bool,_ sweep:Bool,
                            _ add:(CGPoint,CGPoint,CGPoint)->Void) throws {
        let angle = degrees * .pi/180, c = cos(angle),s = sin(angle)
        let dx = (p.x-q.x)/2,dy = (p.y-q.y)/2
        var a = max(1e-9,abs(rx)),b = max(1e-9,abs(ry))
        var x = (c*dx+s*dy)/a, y = (c*dy-s*dx)/b
        let adjust = max(hypot(x,y),1)
        a *= adjust;b *= adjust;x /= adjust;y /= adjust
        let f = sqrt(max(0,1/max(1e-32,x*x+y*y)-1))*(large == sweep ? -1.0 : 1.0)
        let h = y*f,k = -x*f
        let cx = (p.x+q.x)*0.5+c*a*h-s*b*k,cy = (p.y+q.y)*0.5+s*a*h+c*b*k
        var t = atan2(y-k,x-h), span = atan2(-y-k,-x-h)-t
        if sweep && span < 0 { span += 2 * .pi }
        if !sweep && span > 0 { span -= 2 * .pi }
        guard span.isFinite else { throw malformed }
        let n = max(1,Int(ceil(abs(span)/(.pi/2)))),d = span/Double(n)
        let scale = (4.0/3)*tan(d/4)
        func point(_ t:Double,_ v:Double) -> CGPoint {
            let x = a*(cos(t)-sin(t)*v),y = b*(sin(t)+cos(t)*v)
            return .init(x:cx+c*x-s*y,y:cy+s*x+c*y)
        }
        for j in 0..<n {
            add(point(t,scale),point(t+d,-scale),j == n-1 ? q : point(t+d,0));t += d
        }
    }
}

