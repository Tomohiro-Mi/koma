import Foundation

public struct ControlDial:Codable,Hashable,Sendable,Identifiable {
    public var id = UUID()
    public var name:String
    public var curve:ScalarCurve
    public var published = true
    public var low = 0.0
    public var high = 1.0
    public init(_ name:String,_ value:Double = 0.5) { self.name = name;curve = ScalarCurve(value) }
    public var limits:ClosedRange<Double> { low < high ? low...high:0...1 }
}

public struct PropertyLink:Codable,Hashable,Sendable,Identifiable {
    public enum Operation:String,Codable,Sendable,CaseIterable {
        case replace = "置換",add = "加算",multiply = "乗算",minimum = "小さい方",maximum = "大きい方"
    }
    public var id = UUID()
    public var enabled = true
    public var target:RigParameter
    public var source:UUID?
    public var input:RigParameter
    public var operation = Operation.replace
    public var scale = 1.0
    public var offset = 0.0
    /// Positive delay samples an earlier time in the source.
    public var delay = 0.0
    public var extend = false
    public var formula = ""
    public init(_ target:RigParameter,source:UUID? = nil,input:RigParameter) {
        self.target = target;self.source = source;self.input = input
    }
    public func result(_ original:Double,_ signal:Double) -> Double {
        let value = signal*scale+offset
        let y:Double = switch operation {
        case .replace:value
        case .add:original+value
        case .multiply:original*value
        case .minimum:min(value,original)
        case .maximum:max(value,original)
        }
        return y.isFinite ? y.clamped(to:target.limits):original
    }
}

public struct LayerControls:Hashable,Sendable,Codable {
    public var dials = [ControlDial]()
    public var bindings = [PropertyLink]()
    public init() {}
    public var sources:[UUID] { bindings.compactMap(\.source) }
    public var empty:Bool { dials.isEmpty && bindings.isEmpty }
    public mutating func remap(_ map:(UUID)->UUID) {
        for i in bindings.indices { if let id = bindings[i].source { bindings[i].source = map(id) } }
    }
    public func validate() throws {
        guard dials.count <= 64,bindings.count <= 192,
              Set(dials.map(\.id)).count == dials.count,Set(bindings.map(\.id)).count == bindings.count,
              Set(bindings.map(\.target)).count == bindings.count,
              dials.allSatisfy({ a in
                  a.high-a.low >= 0.00001 && max(abs(a.high),abs(a.low)) <= 1e7 && a.curve.valid() && a.name.count <= 180
              }),dials.reduce(0,{ $0+$1.curve.keys.count }) <= 480000,
              bindings.allSatisfy({ x in x.target.writable && abs(x.scale) <= 1e7 && abs(x.offset) <= 1e7 && abs(x.delay) <= 86400 })
        else { throw StudioError("リンク先を重複させず、スライダーの範囲や倍率を確認してください。") }
        for b in bindings where !b.formula.isEmpty { _ = try MotionExpression(b.formula) }
    }
}

/// Values promoted by a child sequence can differ between two occurrences of
/// the same title or scene. The child remains shared and editable.
public struct InstanceValues:Hashable,Codable,Sendable {
    public struct Address:Hashable,Codable,Sendable {
        public let layer:UUID
        public let control:UUID
        public init(_ layer:UUID,_ control:UUID) { self.layer = layer;self.control = control }
    }
    public struct Title:Hashable,Codable,Sendable {
        public var text:String?
        public var color:RGBA?
        public var size:Double?
        public init() {}
    }
    public var dials:[Address:Double] = [:]
    public var titles:[Address:Title] = [:]
    public var empty:Bool { dials.isEmpty && titles.isEmpty }
    public init() {}
    public func validate() throws {
        guard dials.count <= 4096,titles.count <= 4096,dials.values.allSatisfy({ abs($0) <= 1e7 }),
              titles.values.allSatisfy({ v in
                  let color = v.color ?? .white
                  return (v.text?.utf8.count ?? 0) <= 200000 && (0.00001...5).contains(v.size ?? 0.1) &&
                        [color.r,color.g,color.b,color.a].allSatisfy { (0...1).contains($0) }
              }) else { throw StudioError("複合クリップの差し替え設定を確認してください。") }
    }
    public func applying(to src:Clip) -> Clip {
        guard !empty else { return src }
        var c = src
        if var ctl = c.composite?.controls {
            for i in ctl.dials.indices where ctl.dials[i].published {
                let address = Address(src.layerKey,ctl.dials[i].id)
                if let v = dials[address] { ctl.dials[i].curve = ScalarCurve(v.clamped(to:ctl.dials[i].limits)) }
            }
            c.composite?.controls = ctl
        }
        if var title = c.title {
            for i in title.elements.indices where title.elements[i].kind == .text {
                let address = Address(src.layerKey,title.elements[i].id)
                guard let override = titles[address] else { continue }
                if let text = override.text,text != title.elements[i].text {
                    title.elements[i].text = text;title.elements[i].typography = nil
                }
                if let rgb = override.color { title.elements[i].color = rgb }
                if let size = override.size { title.elements[i].size = size }
            }
            c.title = title
        }
        return c
    }
}

public extension Clip {
    var controls:LayerControls {
        get { composite?.controls ?? LayerControls() }
        set { rig.controls = newValue.empty ? nil:newValue }
    }
}


public struct SignalWindow:Equatable,Hashable,Sendable,Codable {
    public var offset:Double
    public var frames:Int
}
public extension Clip {
    func normalizedSignal(_ local:Double) -> Double {
        let frame = local+(signalWindow?.offset ?? 0)
        return (frame/max(1,Double(signalWindow?.frames ?? duration)-1)).clamped(to:0...1)
    }
    var signalDuration:Int { max(1,signalWindow?.frames ?? duration) }
    mutating func inheritSignal(_ source:Clip,offset:Int) {
        let before = source.signalWindow ?? SignalWindow(offset:0,frames:source.duration)
        let start = before.offset+Double(offset)
        signalWindow = start == 0 && before.frames == duration ? nil:SignalWindow(offset:start,frames:before.frames)
    }
}

