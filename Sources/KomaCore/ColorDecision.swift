import Foundation

public struct ColorDecision: Hashable,Codable,Sendable {
    public var label = "Koma"
    public var slope = SIMD3<Double>.one
    public var offset = SIMD3<Double>.zero
    public var power = SIMD3<Double>.one
    public var saturation = 1.0
    public init() {}
    public var valid:Bool {
        slope.min() >= 0 && slope.max() <= 65504 && offset.min() >= -65504 && offset.max() <= 65504
        && power.min() > 0 && power.max() <= 65504 && (0...65504).contains(saturation) && label.count <= 1024
    }
    /// ASC CDL forward with clamping. The incoming values are already in the
    /// grading domain. Do not decode a second transfer function here.
    public func apply(_ rgb:SIMD3<Double>) -> SIMD3<Double> {
        var out = rgb*slope + offset
        for i in 0..<3 { out[i] = pow(out[i].clamped(to:0...1),power[i]) }
        let gray = out.x*0.2126+out.y*0.7152+out.z*0.0722
        return (gray+(out-gray)*saturation).clamped(lowerBound:.zero,upperBound:.one)
    }
    public static func read(_ data:Data) throws -> [Self] {
        guard data.count <= 8*1024*1024 else { throw StudioError("CDL ファイルは 8 MB までです。") }
        let root = try EditXML.root(data)
        var results = [Self]()
        func visit(_ e:XMLElement,_ depth:Int) throws {
            guard depth <= 24,results.count < 4096 else { throw StudioError("CDL の項目が多すぎます。") }
            if e.localName == "ColorCorrection" {
                var result = Self()
                let id = e.field("id") ?? "CDL \(results.count+1)"
                result.label = id
                guard let sop = e.childrenNamed("SOPNode").first else { throw StudioError("「\(id)」に SOPNode がありません。") }
                func triple(_ key:String) throws -> SIMD3<Double> {
                    let field = sop.childrenNamed(key).first?.stringValue ?? ""
                    let parts = field.split(whereSeparator:\.isWhitespace)
                    let n = parts.compactMap { Double($0) }
                    guard parts.count == 3,n.count == 3,n.allSatisfy(\.isFinite) else { throw StudioError("「\(id)」の \(key) に RGB の 3 値が必要です。") }
                    return SIMD3(n[0],n[1],n[2])
                }
                result.slope = try triple("Slope");result.offset = try triple("Offset");result.power = try triple("Power")
                if let sat = e.childrenNamed("SatNode").first {
                    guard let raw = sat.childrenNamed("Saturation").first?.stringValue,
                          let value = Double(raw.trimmingCharacters(in:.whitespacesAndNewlines)) else { throw StudioError("「\(id)」の彩度を確認してください。") }
                    result.saturation = value
                }
                guard result.valid else { throw StudioError("「\(id)」の傾き、指数、または彩度の値が範囲外です。") }
                results.append(result)
            } else {
                for child in e.nodes { try visit(child,depth+1) }
            }
        }
        try visit(root,0)
        guard !results.isEmpty else { throw StudioError("ColorCorrection を含む CC・CCC・CDL を選択してください。") }
        return results
    }
    public enum Format:String,CaseIterable,Sendable { case cc,ccc,cdl }
    public static func write(_ values:[Self],as format:Format = .cc) throws -> Data {
        guard !values.isEmpty,format != .cc || values.count == 1,values.allSatisfy(\.valid) else { throw StudioError("CC は補正 1 件、CCC と CDL は複数件を保存できます。") }
        let ns = "xmlns=\"urn:ASC:CDL:v1.2\""
        var xml = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>"]
        if format == .ccc { xml.append("<ColorCorrectionCollection \(ns)>") }
        if format == .cdl { xml.append("<ColorDecisionList \(ns)>") }
        var names = Set<String>()
        for entry in values {
            var name = entry.label.isEmpty ? "Koma" : entry.label
            var n = 2
            while !names.insert(name).inserted { name = "\(entry.label)-\(n)"; n += 1 }
            func triple(_ k:String,_ v:SIMD3<Double>) -> String { "<\(k)>\(v.x) \(v.y) \(v.z)</\(k)>" }
            if format == .cdl { xml.append("<ColorDecision>") }
            xml.append("<ColorCorrection \(format == .cc ? ns+" " : "")id=\"\(EditXML.escape(name))\">")
            xml.append("<SOPNode>")
            xml.append(triple("Slope",entry.slope));xml.append(triple("Offset",entry.offset));xml.append(triple("Power",entry.power))
            xml.append("</SOPNode>")
            xml.append("<SatNode><Saturation>\(entry.saturation)</Saturation></SatNode>")
            xml.append("</ColorCorrection>")
            if format == .cdl { xml.append("</ColorDecision>") }
        }
        if format == .ccc { xml.append("</ColorCorrectionCollection>") }
        if format == .cdl { xml.append("</ColorDecisionList>") }
        return Data(xml.joined(separator:"\n").utf8)
    }
}

