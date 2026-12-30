import CoreImage
import Foundation
import Testing
@testable import KomaRender
@testable import KomaCore
import simd

@Suite(.serialized,.timeLimit(.minutes(2))) struct PinTests {
    let r = CGRect(x:0,y:0,width:400,height:200)
    @Test func rasterizationAndPartialRender() throws {
        let src = CIImage(color:CIColor(red:1,green:0,blue:0)).cropped(to:CGRect(x:50,y:140,width:20,height:20))
        let sq = CIImage(color:CIColor(red:0,green:1,blue:0)).cropped(to:CGRect(x:320,y:20,width:26,height:22))
        let img = src.composited(over:sq).cropped(to:r)
        var mesh = PinMesh()
        mesh.fixedEdges = false
        var pin = PinMesh.Pin(0.5,0.5)
        pin.record(0);pin.move(0.7,0.8,at:1,record:true)
        mesh.pins.append(pin)
        let result = PinRenderer.apply(img,mesh,time:0.5,size:r.size)
        for soft in [false,true] {
            let ctx = CIContext(options:[.useSoftwareRenderer:soft,.workingColorSpace:NSNull()])
            for box in [r,CGRect(x:50,y:60,width:250,height:70),CGRect(x:91,y:116,width:10,height:9)] {
                var data = [Float](repeating:0,count:Int(box.width*box.height)*4)
                ctx.render(result,toBitmap:&data,rowBytes:Int(box.width)*16,bounds:box,format:.RGBAf,colorSpace:nil)
                var difference:Float = 0
                for n in 0..<(data.count/4) {
                    let x = n%Int(box.width)+Int(box.minX),y = Int(box.maxY)-1-n/Int(box.width)
                    let red:Float = (90..<110).contains(x) && (110..<130).contains(y) ? 1:0
                    let green:Float = (360..<386).contains(x) && (0..<12).contains(y) ? 1:0
                    difference = max(difference,abs(data[n*4]-red),abs(data[n*4+1]-green),abs(data[n*4+3]-red-green))
                }
                #expect(difference<0.004)
            }
            let hdr = CIImage(color:CIColor(red:1,green:0.25,blue:1,alpha:0.5)).cropped(to:r)
                .applyingFilter("CIColorMatrix",parameters:["inputRVector":CIVector(x:3.25,y:0,z:0,w:0)])
            let z = PinRenderer.apply(hdr,mesh,time:0.5,size:r.size)
            let box = CGRect(x:123,y:46,width:101,height:91)
            var data = [Float](repeating:0,count:Int(box.width*box.height)*4)
            ctx.render(z,toBitmap:&data,rowBytes:Int(box.width)*16,bounds:box,format:.RGBAf,colorSpace:nil)
            let err = stride(from:0,to:data.count,by:4).map { i in abs(data[i]-1.625)+abs(data[i+3]-0.5) }
            #expect((err.max() ?? 1)<0.002)
        }
    }

    @Test func rigidLatticeAndPinReordering() throws {
        var mesh = PinMesh.grid(columns:4,rows:3)
        let id = 2*5+1
        mesh.pins[id].move(0.45,0.6,at:0,record:false)
        mesh.pins[id].front.value = 1.0
        let grid = mesh.surface(size:r.size,time:0)
        let center = grid.rows*2/3*(grid.columns+1)+grid.columns/4
        let v = grid.vertices[center]
        #expect(abs(v.x-0.45)<0.00001 && abs(v.y-0.6)<0.00001)
        #expect(grid.indices.suffix(6).contains(UInt32(center)))
        #expect(try PinMesh.read(mesh.archive()) == mesh)
        mesh.pins.removeLast()
        #expect(throws:StudioError.self) { try mesh.validate() }
        var q = PinMesh()
        q.fixedEdges = false
        for x in [0.35,0.65] {
            var pin = PinMesh.Pin(x,0.5)
            pin.move(0.5,0.5+(x-0.5)*2,at:0,record:false)
            q.pins.append(pin)
        }
        let result = q.surface(size:r.size,time:0)
        let err = result.vertices.map { a in abs(a.x-0.5+(a.w-0.5)*0.5)+abs(a.y-0.5-(a.z-0.5)*2) }.max()
        #expect((err ?? 10)<1e-5)
        q.fixedEdges = true
        let held = q.surface(size:r.size,time:0).vertices
        let edges = held.filter { $0.z == 0 || $0.w == 0 || $0.z == 1 || $0.w == 1 }
        #expect(edges.allSatisfy { $0.x == $0.z && $0.y == $0.w })
        q.pins[0].record(0);q.pins[0].record(2)
        let scaled = q.timed { $0*2-1 }
        #expect(scaled.pins[0].times == [-1,3])
    }
}
