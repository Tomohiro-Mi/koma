import Foundation

public struct Modulation: Hashable, Codable, Sendable {
    public enum Channel:String,Hashable,Codable,CaseIterable,Sendable {
        case x = "横位置", y = "縦位置", scale = "拡大率", angle = "回転", opacity = "不透明度", blur = "ぼかし", draw = "描き順"
        public var limits:ClosedRange<Double> {
            switch self {
            case .x,.y: -10...10
            case .scale: 0.001...64
            case .angle: -360000...360000
            case .opacity,.draw: 0...1
            case .blur: 0...2
            }
        }
    }
    public var channel: Channel
    public var source:String
    public init(_ channel:Channel,_ source:String) { self.channel = channel; self.source = source }
}

/// Pure, bounded arithmetic on a frame. The parser accepts no names beyond this list
/// and produces a compact stack program once per rendering plan.
public struct MotionExpression: Sendable {
    private enum Step:Sendable { case number(Double),variable(String),op(String) }
    private static let vars:Set<String> = ["time","frame","fps","progress","duration","beat","phase","value","base","index","count","line","word","pi","e"]
    private static let arity = ["sin":1,"cos":1,"tan":1,"abs":1,"sqrt":1,"floor":1,"ceil":1,"round":1,"frac":1,"noise":1,
                                "min":2,"max":2,"pow":2,"wiggle":2,"loop":2,"pingpong":2,"step":2,
                                "clamp":3,"mix":3,"ease":3,"if":3]
    private let program:[Step]
    public init(_ source:String) throws {
        guard (1...512).contains(source.utf8.count) else { throw StudioError("数式は 1〜512 バイトで入力してください。") }
        var parser = Parser(text:Array(source.lowercased().utf8))
        try parser.expression(0,0)
        parser.space()
        guard parser.i == parser.text.count else { throw parser.fail("式の続きが読めません") }
        program = parser.steps
    }
    private struct Parser {
        let text:[UInt8]
        var i = 0, steps:[Step] = []
        var ch:UInt8 { i < text.count ? text[i] : 0 }
        func fail(_ message:String) -> StudioError { StudioError("\(i+1) 文字目　\(message)") }
        mutating func space() { while ch == 32 || ch == 10 || ch == 13 || ch == 9 { i += 1 } }
        mutating func eat(_ b:UInt8) -> Bool {
            space()
            if ch == b { i += 1; return true }
            return false
        }
        mutating func expression(_ minPrecedence:Int,_ depth:Int) throws {
            guard depth < 32, steps.count < 220 else { throw fail("式が複雑すぎます") }
            space()
            if eat(40) {
                try expression(0,depth+1)
                guard eat(41) else { throw fail("閉じ括弧が必要です") }
            } else if eat(45) {
                try expression(3,depth+1); steps.append(.op("neg"))
            } else if eat(43) { try expression(3,depth+1) }
            else if (48...57).contains(ch) || ch == 46 {
                let start = i
                while (48...57).contains(ch) || ch == 46 { i += 1 }
                guard let d = Double(String(decoding:text[start..<i],as:UTF8.self)),d.isFinite else { throw fail("数を確認してください") }
                steps.append(.number(d))
            } else if (97...122).contains(ch) {
                let start = i
                while (97...122).contains(ch) { i += 1 }
                let name = String(decoding:text[start..<i],as:UTF8.self)
                if let n = MotionExpression.arity[name] {
                    guard eat(40) else { throw fail("関数の後に ( が必要です") }
                    for k in 0..<n {
                        if k > 0 && !eat(44) { throw fail("\(name) には \(n) 個の引数が必要です") }
                        try expression(0,depth+1)
                    }
                    guard eat(41) else { throw fail("関数の閉じ括弧が必要です") }
                    steps.append(.op(name))
                } else if MotionExpression.vars.contains(name) { steps.append(.variable(name)) }
                else { throw fail("\(name) は使えません") }
            } else { throw fail("数・変数・関数が必要です") }
            while true {
                space()
                let op = ch
                let prec:Int
                switch op { case 60,62: prec = 0; case 43,45: prec = 1; case 42,47,37: prec = 2; case 94: prec = 3; default:return }
                if prec < minPrecedence { return }
                i += 1
                try expression(op == 94 ? prec : prec+1,depth+1)
                steps.append(.op(String(UnicodeScalar(op))))
            }
        }
    }
    public func evaluate(value:Double,time:Double,fps:FrameRate,duration:Double,beat:Double = 0,phase:Double = 0,index:Int = 0,count:Int = 1,line:Int = 0,word:Int = 0,base:Double? = nil) -> Double {
        var stack = [Double]()
        stack.reserveCapacity(12)
        func frac(_ a:Double) -> Double { a - floor(a) }
        func noise(_ x:Double) -> Double {
            func at(_ n:Double) -> Double { 2*frac(sin(n*127.1+311.7)*43758.5453123)-1 }
            let a = floor(x), t = frac(x)
            return at(a)+(at(a+1)-at(a))*t*t*(3-2*t)
        }
        for part in program {
            switch part {
            case .number(let n): stack.append(n)
            case .variable(let v):
                switch v {
                case "time":stack.append(time)
                case "frame":stack.append(time*Double(fps))
                case "fps":stack.append(Double(fps))
                case "progress":stack.append((time/max(1e-9,duration)).clamped(to:0...1))
                case "duration":stack.append(duration)
                case "beat":stack.append(beat)
                case "phase":stack.append(phase)
                case "index":stack.append(Double(index))
                case "count":stack.append(Double(count))
                case "line":stack.append(Double(line))
                case "word":stack.append(Double(word))
                case "base":stack.append(base ?? value)
                case "pi":stack.append(.pi)
                case "e":stack.append(M_E)
                default:stack.append(value)
                }
            case .op(let name):
                let n = Self.arity[name] ?? (name == "neg" ? 1 : 2)
                guard stack.count >= n else { return value }
                let c = n == 3 ? stack.removeLast() : 0
                let b = n >= 2 ? stack.removeLast() : 0
                let a = stack.removeLast()
                let r:Double
                switch name {
                case "+":r = a+b
                case "-":r = a-b
                case "*":r = a*b
                case "/":r = a/b
                case "%":r = a.truncatingRemainder(dividingBy:b)
                case "<":r = a < b ? 1 : 0
                case ">":r = a > b ? 1 : 0
                case "^","pow":r = pow(a,b)
                case "neg":r = -a
                case "sin":r = sin(a)
                case "cos":r = cos(a)
                case "tan":r = tan(a)
                case "abs":r = abs(a)
                case "sqrt":r = sqrt(a)
                case "floor":r = floor(a)
                case "ceil":r = ceil(a)
                case "round":r = a.rounded()
                case "frac":r = frac(a)
                case "noise":r = noise(a)
                case "min":r = min(a,b)
                case "max":r = max(a,b)
                case "step":r = b < a ? 0 : 1
                case "wiggle":r = value+noise(time*a)*b
                case "loop":r = frac(a/b)*b
                case "pingpong":r = (1-abs(2*frac(0.5*a/b)-1))*b
                case "clamp":r = min(max(a,min(b,c)),max(b,c))
                case "if":r = a != 0 ? b : c
                case "mix":r = a+(b-a)*c
                case "ease":
                    let t = c.clamped(to:0...1)
                    r = a+(b-a)*t*t*(3-2*t)
                default:return value
                }
                guard r.isFinite else { return value }
                stack.append(r)
            }
        }
        return stack.count == 1 && stack[0].isFinite ? stack[0] : value
    }
}
