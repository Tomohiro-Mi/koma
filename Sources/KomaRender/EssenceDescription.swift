import Foundation
import KomaCore

/// IMF の CPL に載せる映像・音声の説明。MXF のヘッダーを読み、同じ値を RegXML（SMPTE ST 2001-1）に写す。
/// 対象は Koma が作る JPEG 2000 の RGB 映像と PCM の音声だけ。
enum EssenceDescription {
    private enum Form { case uuid,int,signed,rational,label,text,ascii,hex,flag,layout,sizing,lines,frame,scan,primaries,point,children }
    /// 項目の識別子（先頭 8 バイトと版は除く）→ 名前と書き方
    private static let table:[String:(String,Form)] = [
        "0101150200000000":("InstanceID",.uuid),"0601010406100000":("SubDescriptors",.children),"0601010305000000":("LinkedTrackID",.int),
        "0406010100000000":("SampleRate",.rational),"0406010200000000":("EssenceLength",.int),"0601010401020000":("ContainerFormat",.label),
        "0401030104000000":("FrameLayout",.frame),"0401030205000000":("VideoLineMap",.lines),"0401050202000000":("StoredWidth",.int),"0401050201000000":("StoredHeight",.int),
        "0401010101000000":("ImageAspectRatio",.rational),"0401020101010200":("TransferCharacteristic",.label),"0401060100000000":("PictureCompression",.label),
        "0401020101030100":("CodingEquations",.label),"0401020101060100":("ColorPrimaries",.label),
        "0420040101010000":("MasteringDisplayPrimaries",.primaries),"0420040101020000":("MasteringDisplayWhitePointChromaticity",.point),
        "0420040101030000":("MasteringDisplayMaximumLuminance",.int),"0420040101040000":("MasteringDisplayMinimumLuminance",.int),
        "040105030b000000":("ComponentMaxRef",.int),"040105030c000000":("ComponentMinRef",.int),"0401040401000000":("ScanningDirection",.scan),"0401050306000000":("PixelLayout",.layout),
        "0401060301000000":("Rsiz",.int),"0401060302000000":("Xsiz",.int),"0401060303000000":("Ysiz",.int),"0401060304000000":("XOsiz",.int),"0401060305000000":("YOsiz",.int),
        "0401060306000000":("XTsiz",.int),"0401060307000000":("YTsiz",.int),"0401060308000000":("XTOsiz",.int),"0401060309000000":("YTOsiz",.int),"040106030a000000":("Csiz",.int),
        "040106030b000000":("PictureComponentSizing",.sizing),"040106030c000000":("CodingStyleDefault",.hex),"040106030d000000":("QuantizationDefault",.hex),"040106030e000000":("J2CLayout",.layout),
        "0402030101010000":("AudioSampleRate",.rational),"0402030104000000":("Locked",.flag),"0402010104000000":("ChannelCount",.int),"0402030304000000":("QuantizationBits",.int),
        "0402030201000000":("BlockAlign",.int),"0402030305000000":("AverageBytesPerSecond",.int),"0402010105000000":("ChannelAssignment",.label),
        "0103070101000000":("MCALabelDictionaryID",.label),"0103070105000000":("MCALinkID",.uuid),"0103070102000000":("MCATagSymbol",.text),"0103070103000000":("MCATagName",.text),
        "0301010203150000":("RFC5646SpokenLanguage",.ascii),"0105100000000000":("MCATitle",.text),"0105110000000000":("MCATitleVersion",.text),
        "0302010220000000":("MCAAudioContentKind",.text),"0302010221000000":("MCAAudioElementKind",.text),"0103040a00000000":("MCAChannelID",.int),"0103070106000000":("SoundfieldGroupLinkID",.uuid),
    ]
    private static let groups:[String:String] = ["01012900":"RGBADescriptor","01014800":"WAVEPCMDescriptor","01015a00":"JPEG2000SubDescriptor",
                                                 "01016b00":"AudioChannelLabelSubDescriptor","01016c00":"SoundfieldGroupLabelSubDescriptor"]
    private struct Item { let name:String;var fields:[(String,Data)] }

    static func read(_ url:URL) throws -> String {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        // ヘッダーは先頭にある。映像本体（数十 GB）は読まない。
        guard let data = try file.read(upToCount:2*1024*1024) else { throw StudioError("MXF を読み取れません。") }
        let sets = try parse(data)
        guard let root = sets.values.first(where:{ ["RGBADescriptor","WAVEPCMDescriptor"].contains($0.name) }) else { throw StudioError("MXF の映像・音声の説明を見つけられません。") }
        return try write(root,sets,space:"http://www.smpte-ra.org/reg/395/2014/13/1/aaf",indent:"      ")
    }
    private static func hex(_ d:Data) -> String { d.map { String(format:"%02x",$0) }.joined() }
    private static func number(_ d:Data) -> UInt64 { d.reduce(0) { $0<<8|UInt64($1) } }
    private static func uuid(_ d:Data) -> String {
        let h = Array(hex(d));guard h.count == 32 else { return "" }
        return "urn:uuid:"+[h[0..<8],h[8..<12],h[12..<16],h[16..<20],h[20..<32]].map { String($0) }.joined(separator:"-")
    }
    private static func parse(_ data:Data) throws -> [String:Item] {
        var i = 0,primer = [String:String](),sets = [String:Item]()
        func slice(_ a:Int,_ n:Int) -> Data? { n >= 0 && a >= 0 && a+n <= data.count ? data.subdata(in:a..<(a+n)) : nil }
        while let key = slice(i,16),let first = slice(i+16,1)?.first,key.starts(with:[0x06,0x0e,0x2b,0x34]) {
            var at = i+17,length = Int(first)
            if first&0x80 != 0 {
                let n = Int(first&0x7f)
                guard n <= 8,let raw = slice(at,n),number(raw) < UInt64(Int32.max) else { break }
                length = Int(number(raw));at += n
            }
            guard let value = slice(at,length) else { break }
            i = at+length
            let code = hex(key)
            if code.hasPrefix("060e2b34020501") && code.hasSuffix("0d01020101050100") {
                guard value.count >= 8 else { throw StudioError("MXF のヘッダーが壊れています。") }
                let n = Int(number(value.prefix(4)))
                guard value.count >= 8+n*18 else { throw StudioError("MXF のヘッダーが壊れています。") }
                for k in 0..<n { let e = value.subdata(in:(8+k*18)..<(26+k*18));primer[hex(e.prefix(2))] = String(hex(e.suffix(16)).suffix(16)) }
            } else if code.hasPrefix("060e2b340253"),let name = groups[String(code.suffix(8))] {
                var item = Item(name:name,fields:[]),p = 0
                while p+4 <= value.count {
                    let n = Int(number(value.subdata(in:(p+2)..<(p+4))))
                    guard p+4+n <= value.count else { throw StudioError("MXF のヘッダーが壊れています。") }
                    if let id = primer[hex(value.subdata(in:p..<(p+2)))] { item.fields.append((id,value.subdata(in:(p+4)..<(p+4+n)))) }
                    p += 4+n
                }
                if let id = item.fields.first(where:{ table[$0.0]?.0 == "InstanceID" }) { sets[uuid(id.1)] = item }
            }
        }
        return sets
    }
    private static func write(_ item:Item,_ sets:[String:Item],space:String?,indent:String) throws -> String {
        let names = space.map { " xmlns:r0=\"\($0)\" xmlns:r1=\"http://www.smpte-ra.org/reg/335/2012\" xmlns:r2=\"http://www.smpte-ra.org/reg/2003/2012\"" } ?? ""
        var out = "\(indent)<r0:\(item.name)\(names)>\n"
        for (id,d) in item.fields {
            guard let (name,form) = table[id] else { continue }
            let body:String
            switch form {
            case .uuid:body = uuid(d)
            case .int,.signed:body = String(number(d))
            case .rational:body = "\(number(d.prefix(4)))/\(number(d.suffix(4)))"
            case .label:
                let h = Array(hex(d))
                body = "urn:smpte:ul:"+stride(from:0,to:32,by:8).map { String(h[$0..<$0+8]) }.joined(separator:".")
            case .text:body = PackageList.escape(String(data:d,encoding:.utf16BigEndian) ?? "")
            case .ascii:body = PackageList.escape(String(decoding:d,as:UTF8.self))
            case .hex:body = hex(d)
            case .flag:body = d.first == 0 ? "False" : "True"
            case .frame:body = ["FullFrame","SeparateFields","OneField","MixedFields","SegmentedFrame"][min(4,Int(number(d)))]
            case .scan:body = "ScanningDirection_LeftToRightTopToBottom"
            case .layout:
                body = "\n"+stride(from:0,to:min(16,d.count),by:2).map { k in
                    let b = [UInt8](d),code = [0x52:"CompRed",0x47:"CompGreen",0x42:"CompBlue",0x41:"CompAlpha"][b[k]] ?? "CompNull"
                    return "\(indent)    <r2:RGBAComponent><r2:Code>\(code)</r2:Code><r2:ComponentSize>\(b[k+1])</r2:ComponentSize></r2:RGBAComponent>\n"
                }.joined()+indent+"  "
            case .sizing:
                let b = [UInt8](d.dropFirst(8))
                body = "\n"+stride(from:0,to:b.count-2,by:3).map { k in
                    "\(indent)    <r2:J2KComponentSizing><r2:Ssiz>\(b[k])</r2:Ssiz><r2:XRSiz>\(b[k+1])</r2:XRSiz><r2:YRSiz>\(b[k+2])</r2:YRSiz></r2:J2KComponentSizing>\n"
                }.joined()+indent+"  "
            case .lines:
                body = stride(from:8,to:d.count-3,by:4).map { "<r2:Int32>\(number(d.subdata(in:$0..<$0+4)))</r2:Int32>" }.joined()
            case .point,.primaries:
                let v = stride(from:0,to:d.count,by:2).map { number(d.subdata(in:$0..<$0+2)) }
                let points = stride(from:0,to:v.count,by:2).map { "<r2:X>\(v[$0])</r2:X><r2:Y>\(v[$0+1])</r2:Y>" }
                body = form == .point ? points.joined() : points.map { "<r2:ColorPrimary>\($0)</r2:ColorPrimary>" }.joined()
            case .children:
                var text = "\n"
                for k in 0..<max(0,(d.count-8)/16) {
                    if let child = sets[uuid(d.subdata(in:(8+k*16)..<(24+k*16)))] { text += try write(child,sets,space:nil,indent:indent+"    ")+"\n" }
                }
                body = text+indent+"  "
            }
            out += "\(indent)  <r1:\(name)>\(body)</r1:\(name)>\n"
        }
        return out+"\(indent)</r0:\(item.name)>"
    }
}
