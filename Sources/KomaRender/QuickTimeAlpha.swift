import Foundation
import KomaCore

/// Remuxing a layered HEVC track through a base-layer muxer can remove alpha parameter sets.
/// The encoded packets are copied, so restore our own writer's complete video sample description.
/// Only private staged, non-fragmented output with a final moov is accepted. mdat never moves.
enum QuickTimeAlpha {
    private struct Atom {
        let offset:Int64
        let size:Int64
        let kind:String
        let header:Int64
        var end:Int64 { offset+size }
        var contents:Range<Int64> { (offset+header)..<end }
    }
    private static var malformed:StudioError { StudioError("MOV の透過情報を安全に引き継げませんでした。") }
    private static func read(_ file:FileHandle,_ offset:Int64,_ length:Int) throws -> Data {
        guard offset>=0,length>0,length<=4*1024*1024 else { throw malformed }
        try file.seek(toOffset:UInt64(offset))
        guard let data=try file.read(upToCount:length),data.count==length else { throw malformed }
        return data
    }
    private static func number(_ data:Data) -> Int64 {
        var v:Int64=0
        for b in data {
            if v>Int64.max>>8 { return -1 }
            v=(v<<8)|Int64(b)
        }
        return v
    }
    private static func atoms(_ file:FileHandle,_ range:Range<Int64>) throws -> [Atom] {
        var found=[Atom](),pos=range.lowerBound
        while range.upperBound-pos>=8 {
            guard found.count<4096 else { throw malformed }
            let data=try read(file,pos,8)
            let tag=String(decoding:data.suffix(4),as:UTF8.self)
            var size=number(data.prefix(4))
            let header:Int64=size==1 ? 16 : 8
            if size==1 { size=number(try read(file,pos+8,8)) }
            if size==0 { size=range.upperBound-pos }
            guard size>=header,size<=range.upperBound-pos else { throw malformed }
            found.append(Atom(offset:pos,size:size,kind:tag,header:header))
            pos+=size
        }
        return found
    }
    private static func description(_ file:FileHandle,final:Bool) throws -> ([Atom],Atom,Data) {
        let length=Int64(try file.seekToEnd())
        let top=try atoms(file,0..<length)
        guard let moov=top.first(where:{ $0.kind=="moov" }),!final || moov.end==length,
              top.contains(where:{ $0.kind=="mdat" }),!top.contains(where:{ $0.kind=="moof" }) else { throw malformed }
        for track in try atoms(file,moov.contents) where track.kind=="trak" {
            var parents=[moov,track]
            for name in ["mdia","minf","stbl"] {
                guard let parent=parents.last,let atom=try atoms(file,parent.contents).first(where:{ $0.kind==name }) else { throw malformed }
                parents.append(atom)
            }
            guard let table=parents.last,let stsd=try atoms(file,table.contents).first(where:{ $0.kind=="stsd" }),
                  stsd.header==8,stsd.size>=24 else { continue }
            let bytes=try read(file,stsd.offset,Int(stsd.size))
            guard String(decoding:bytes[20..<24],as:UTF8.self)=="hvc1" else { continue }
            guard number(bytes[12..<16])==1,number(bytes[16..<20])==stsd.size-16,
                  bytes.range(of:Data("hvcC".utf8)) != nil else { throw malformed }
            return (parents,stsd,bytes)
        }
        throw malformed
    }
    static func preserve(source:URL,movie:URL,flag:MediaWork.Cancellation) throws {
        let clean=try FileHandle(forReadingFrom:source)
        defer { try? clean.close() }
        let updated=try FileHandle(forUpdating:movie)
        defer { try? updated.close() }
        let (_,_,original)=try description(clean,final:false)
        let (parents,table,current)=try description(updated,final:true)
        if original==current { return }
        let delta=Int64(original.count-current.count)
        let end=Int64(try updated.seekToEnd())
        guard parents.allSatisfy({ $0.header==8 && $0.size+delta>8 && $0.size+delta<Int64(UInt32.max) }) else { throw malformed }
        // Overlap-safe tail copy, bounded memory even on long edits.
        let chunk:Int64=1024*1024
        var remaining=end-table.end
        while remaining>0 && delta != 0 {
            try flag.check()
            let n=min(chunk,remaining)
            let pos=delta>0 ? table.end+remaining-n : end-remaining
            let data=try read(updated,pos,Int(n))
            try updated.seek(toOffset:UInt64(pos+delta));try updated.write(contentsOf:data)
            remaining-=n
        }
        try updated.seek(toOffset:UInt64(table.offset));try updated.write(contentsOf:original)
        if delta<0 { try updated.truncate(atOffset:UInt64(end+delta)) }
        for atom in parents {
            var size=UInt32(atom.size+delta).bigEndian
            try updated.seek(toOffset:UInt64(atom.offset))
            try updated.write(contentsOf:withUnsafeBytes(of:&size) { Data($0) })
        }
        guard try description(updated,final:true).2==original else { throw malformed }
    }
}
