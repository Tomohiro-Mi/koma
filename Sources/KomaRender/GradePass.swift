import CoreImage
import Foundation
import KomaCore

extension FrameRenderer {
    func gradeLayer(_ input:CIImage,_ c:Clip,_ plan:RenderPlan,_ frame:Double,_ size:CGSize) -> CIImage {
        guard let graph = c.gradeGraph,graph.enabled,!graph.nodes.isEmpty else { return flowOut(input,c,plan) }
        let time = c.designTime(frame-Double(c.start),fps:plan.project.fps)
        return flowOut(colorGraph(input,graph,seconds:time,size:size),c,plan)
    }
    public func colorGraph(_ input:CIImage,_ graph:ColorGraph,seconds:Double,size:CGSize) -> CIImage {
        let needed = graph.active
        guard !needed.isEmpty else { return input }
        let rect = CGRect(origin:.zero,size:size)
        var results = [UUID:CIImage]()
        func source(_ id:UUID?) -> CIImage { id.flatMap { results[$0] } ?? input }
        func kernel(_ name:String,_ args:[Any],_ backup:CIImage) -> CIImage {
            (Kernels.kernel(name) as? CIColorKernel)?.apply(extent:rect,arguments:args) ?? backup
        }
        func rgb(_ v:SIMD3<Double>,_ w:Double? = nil) -> CIVector {
            guard let w else { return CIVector(x:v.x,y:v.y,z:v.z) }
            return CIVector(x:v.x,y:v.y,z:v.z,w:w)
        }
        func vec(_ v:Double,_ a:Double,_ b:Double,_ c:Double) -> CIVector { CIVector(x:v,y:a,z:b,w:c) }
        let white = CIImage(color:.white).cropped(to:rect)
        for reference in graph.nodes where needed.contains(reference.id) {
            let n = reference.sample(seconds)
            let base = source(n.input)
            guard n.enabled else { results[n.id] = base; continue }
            var top = base
            switch n.kind {
            case .balance: top = grade(base,n.adjustment,time:seconds,size:size)
            case .cdl:
                let d = n.decision
                top = kernel("gradeCDL",[base,rgb(d.slope),rgb(d.offset),rgb(d.power),d.saturation],base)
            case .zone:
                let z = n.zone
                top = kernel("gradeZone",[base,vec(z.center,z.width,z.softness,z.exposure),vec(z.red,z.green,z.blue,z.saturation)],base)
            case .hue:
                let map = kernel("gradeHueInputs",[base],base)
                let changed = curve(map,n.adjustment.curves)
                top = kernel("gradeHueOutput",[base,changed],base)
            case .channels:
                let v = n.channels
                top = base.applyingFilter("CIColorMatrix",parameters:["inputRVector":rgb(v.red,0),"inputGVector":rgb(v.green,0),
                      "inputBVector":rgb(v.blue,0),"inputBiasVector":rgb(v.constant,0)])
            case .lut:
                if let t = n.table, (2...65).contains(t.size),t.data.count == t.size*t.size*t.size*16 {
                    top = cube(base,LUTStore.Table(size:t.size,data:t.data,title:t.title),1)
                }
            case .combine:top = source(n.second)
            case .alpha,.matte: break
            }
            let maskType:Double = n.kind == .alpha ? 2 : (n.kind == .matte ? 1 : 0)
            if n.strength == 1 && n.window == nil && n.key == nil && maskType == 0 && n.kind != .combine {
                results[n.id] = top.cropped(to:rect);continue
            }
            let region:CIImage
            if let w = n.window {
                region = regionMask(w.path.value(at:seconds),base,size,feather:w.feather,expand:w.expand) ?? white
            } else { region = white }
            let k = n.key ?? ColorRange()
            let op = n.kind == .combine ? Double(GradeNode.Mix.allCases.firstIndex(of:n.mix) ?? 0) : 0
            results[n.id] = kernel("gradeComposite",[base,top,region,vec(k.hue,k.width,k.softness,n.key == nil ? 0 : 1),
                vec(k.satMin,k.satMax,k.satSoft,k.inverse ? 1 : 0),vec(k.lumMin,k.lumMax,k.lumSoft,0),
                vec(n.strength,maskType,op,n.window?.inverse == true ? 1 : 0)],base)
        }
        return source(graph.output)
    }
}

public enum LookExchange {
    public static func table(_ data:Data,name:String,source:String = "") throws -> ColorTable {
        guard data.count <= 100*1024*1024,let raw = String(data:data,encoding:.utf8),
              !raw.contains("LUT_1D_SIZE"),let cube = LUTStore.parse(raw) else {
            throw StudioError("3D の .cube を読み込めません。ファイルの形式と格子数を確認してください。")
        }
        let result = ColorTable(cube.title.isEmpty ? name : cube.title,size:cube.size,data:cube.data,source:source)
        try result.validate();return result
    }
    /// A red-fastest lattice sent through exactly the same CI pipeline as a frame.
    /// Only operations independent of position, neighboring pixels and alpha can bake.
    public static func bake(_ graph:ColorGraph,seconds:Double = 0,dimension n:Int = 33,title:String = "Koma") throws -> ColorTable {
        try graph.canBake(at:seconds)
        guard [17,33,65].contains(n) else { throw StudioError("LUT は 17・33・65 点から選択してください。") }
        let steps = (0..<n).map { Float($0)/Float(n-1) }
        var v = [Float]();v.reserveCapacity(n*n*n*4)
        for b in steps { for g in steps { for r in steps { v.append(r);v.append(g);v.append(b);v.append(1) } } }
        let size = CGSize(width:n*n,height:n)
        let data = v.withUnsafeBufferPointer { Data(buffer:$0) }
        let identity = CIImage(bitmapData:data,bytesPerRow:n*n*16,size:size,format:.RGBAf,colorSpace:ColorSpaces.srgb)
        let output = FrameRenderer.shared.colorGraph(identity,graph,seconds:seconds,size:size)
        FrameRenderer.shared.context.render(output,toBitmap:&v,rowBytes:n*n*16,bounds:CGRect(origin:.zero,size:size),format:.RGBAf,colorSpace:ColorSpaces.srgb)
        let table = ColorTable(title,size:n,data:v.withUnsafeBufferPointer { Data(buffer:$0) })
        try table.validate();return table
    }
    public static func write(_ table:ColorTable) throws -> Data {
        try table.validate()
        let title = table.title.replacingOccurrences(of:"\"",with:"").split(whereSeparator:\.isNewline).joined(separator:" ")
        var output = "TITLE \"\(title)\"\nLUT_3D_SIZE \(table.size)\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n"
        output.reserveCapacity(table.data.count*2)
        table.data.withUnsafeBytes { bytes in
            for offset in stride(from:0,to:bytes.count,by:16) {
                func v(_ n:Int) -> Float { bytes.loadUnaligned(fromByteOffset:offset+n,as:Float.self) }
                output += "\(v(0)) \(v(4)) \(v(8))\n"
            }
        }
        return Data(output.utf8)
    }
}

