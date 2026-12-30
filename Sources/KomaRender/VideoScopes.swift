import CoreGraphics
import CoreVideo
import Foundation

/// 合成後の SDR プレビューから最大 360×216 点を抽出する。表示は映像の符号値に基づく目安。
public struct VideoScopes: Sendable {
    public let waveform: CGImage
    public let parade: CGImage
    public let chroma: CGImage
    public let average: Double
    public let nearBlack: Double
    public let nearWhite: Double
    public let samples: Int
    public let meanRGB: SIMD3<Double>

    public static func analyze(_ pixel: CVPixelBuffer) -> Self? {
        guard CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return nil }
        return analyze(base.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidth(pixel),
                       height: CVPixelBufferGetHeight(pixel), row: CVPixelBufferGetBytesPerRow(pixel))
    }

    static func analyze(_ base: UnsafePointer<UInt8>, width: Int, height: Int, row: Int) -> Self? {
        guard width > 0, height > 0, width <= row/4 else { return nil }
        let nx = min(360,width), ny = min(216,height)
        let w = 240, h = 120, d = 164
        var wave = [Int](repeating: 0, count: w*h), colors = wave
        var hue = [SIMD4<Int32>](repeating: .zero, count: d*d)
        var black = 0, white = 0
        var rgb = SIMD3<Double>.zero
        var sum = 0.0
        for j in 0..<ny {
            let scan = base.advanced(by: ((j*2+1)*height/(2*ny))*row)
            for i in 0..<nx {
                let p = scan.advanced(by: ((i*2+1)*width/(2*nx))*4)
                let r = Int(p[2]), g = Int(p[1]), b = Int(p[0])
                rgb += SIMD3(Double(r),Double(g),Double(b))
                let y = 0.2126*Double(r) + 0.7152*Double(g) + 0.0722*Double(b)
                sum += y
                if y <= 2.55 { black += 1 }
                if y >= 252.45 { white += 1 }
                let x = (i*2+1)*w/(2*nx)
                wave[(h-1-Int((y*Double(h-1)/255).rounded()))*w+x] += 1
                let sx = x/3
                colors[(h-1-r*(h-1)/255)*w+sx] += 1
                colors[(h-1-g*(h-1)/255)*w+sx+w/3] += 1
                colors[(h-1-b*(h-1)/255)*w+sx+2*w/3] += 1
                let u = 0.5+(Double(b)-y)/(255*1.8556)
                let v = 0.5-(Double(r)-y)/(255*1.5748)
                let index = Int(v*Double(d)).clamped(to: 0...d-1)*d + Int(u*Double(d)).clamped(to: 0...d-1)
                hue[index] &+= SIMD4(Int32(r), Int32(g), Int32(b), 1)
            }
        }
        let brightness = (0..<257).map { $0 == 0 ? 0 : min(255, Int(58+42*sqrt(Double($0)))) }
        let palette = [(255,104,104), (87,235,147), (100,163,255)]
        guard let a = plot(w,h,{ i in
            let value = brightness[min(256,wave[i])]
            return (value*85/100, value, value*98/100)
        }), let b = plot(w,h,{ i in
            let v = brightness[min(256, colors[i])]
            let p = palette[(i%w)/(w/3)]
            return (p.0*v/255,p.1*v/255,p.2*v/255)
        }), let c = plot(d,d,{ i in
            let point = hue[i]
            if point.w == 0 { return (0,0,0) }
            let v = brightness[min(256,Int(point.w)*3)]
            let denom = max(1,max(point.x, max(point.y,point.z)))
            func channel(_ c: Int32) -> Int { (Int(c)*210/Int(denom)+45)*v/255 }
            return (channel(point.x),channel(point.y),channel(point.z))
        }) else { return nil }
        let count = Double(nx*ny)
        return Self(waveform: a, parade: b, chroma: c, average: sum/(255*count),
                    nearBlack: Double(black)/count, nearWhite: Double(white)/count, samples: nx*ny,
                    meanRGB: rgb/(count*255))
    }

    private static func plot(_ w: Int, _ h: Int, _ color: (Int) -> (Int, Int, Int)) -> CGImage? {
        var data = [UInt8](repeating: 255, count: w*h*4)
        for i in 0..<(w*h) {
            let (r,g,b) = color(i)
            data[i*4] = UInt8(max(r,19)); data[i*4+1] = UInt8(max(g,21)); data[i*4+2] = UInt8(max(b,24))
        }
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w*4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

public extension VideoScopes {
    /// Match the player probe's BGRA packing when inspecting a still or node.
    static func analyze(_ image:CGImage) -> Self? {
        let k = min(1,480.0/Double(max(1,image.width,image.height)))
        let w = max(1,Int(Double(image.width)*k)),h = max(1,Int(Double(image.height)*k))
        var buffer = [UInt8](repeating:0,count:w*h*4)
        return buffer.withUnsafeMutableBufferPointer { bytes -> Self? in
            guard let ptr = bytes.baseAddress,let ctx = CGContext(data:ptr,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                space:ColorSpaces.srgb,bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue|CGBitmapInfo.byteOrder32Little.rawValue)
                else { return nil }
            ctx.interpolationQuality = .medium
            ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
            return analyze(ptr,width:w,height:h,row:w*4)
        }
    }
}

