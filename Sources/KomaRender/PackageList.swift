import CoreGraphics
import CryptoKit
import Foundation
import KomaCore

/// 映像と音の MXF を束ねる一覧（CPL・PKL・ASSETMAP）
struct PackageList:Sendable {
    struct Track:Sendable { let id:UUID;let name:String }
    let spec:CinemaPackage
    let title:String
    let date:Date
    let frames:Int
    let fps:FrameRate
    let canvas:CGSize
    let active:CGSize
    let samples:Int
    let picture:Track
    let sound:Track
    let cpl:UUID
    let pkl:UUID
    let map:UUID

    static func escape(_ s:String) -> String {
        String(s.unicodeScalars.filter { $0.value >= 32 }.map(Character.init)).replacingOccurrences(of:"&",with:"&amp;")
            .replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
    }
    private var issuer:String { Self.escape(spec.issuer.isEmpty ? "Koma" : spec.issuer) }
    private var issued:String {
        let f = ISO8601DateFormatter();f.formatOptions = [.withInternetDateTime];f.timeZone = TimeZone(identifier:"UTC")
        return f.string(from:date).replacingOccurrences(of:"Z",with:"+00:00")
    }
    private static let head = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"

    func write(_ folder:URL,flag:MediaWork.Cancellation) throws {
        func save(_ text:String,_ name:String) throws { try Data(text.utf8).write(to:folder.appendingPathComponent(name),options:.withoutOverwriting) }
        let cplName = "CPL_\(cpl.short).xml",pklName = "PKL_\(pkl.short).xml"
        var files:[(id:UUID,name:String,type:String,text:String)] = [(picture.id,picture.name,"application/mxf","Picture"),(sound.id,sound.name,"application/mxf","Sound")]
        // 大きいファイルの検査値を先に求め、CPL にも載せる
        let hashes = try Dictionary(uniqueKeysWithValues:files.map { ($0.id,try Self.digest(folder.appendingPathComponent($0.name),flag)) })
        if spec.kind == .dcp { try save(cinemaCPL(hashes),cplName) }
        else {
            try save(masterCPL(hashes,folder:folder),cplName)
        }
        files.append((cpl,cplName,"text/xml","CPL"))
        let rows = try files.map { f -> (UUID,String,String,String,Int,String) in
            let url = folder.appendingPathComponent(f.name)
            let hash = try hashes[f.id] ?? Self.digest(url,flag)
            return (f.id,f.name,f.type,f.text,try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0,hash)
        }
        try save(packing(rows),pklName)
        var entries = "    <Asset>\n      <Id>\(pkl.urn)</Id>\n      <PackingList>true</PackingList>\n"
        entries += "      <ChunkList><Chunk><Path>\(pklName)</Path></Chunk></ChunkList>\n    </Asset>\n"
        for r in rows { entries += "    <Asset>\n      <Id>\(r.0.urn)</Id>\n      <ChunkList><Chunk><Path>\(r.1)</Path></Chunk></ChunkList>\n    </Asset>\n" }
        let ns = "http://www.smpte-ra.org/schemas/429-9/2007/AM"
        try save(Self.head+"""
        <AssetMap xmlns="\(ns)">
          <Id>\(map.urn)</Id>
          <Creator>Koma</Creator>
          <VolumeCount>1</VolumeCount>
          <IssueDate>\(issued)</IssueDate>
          <Issuer>\(issuer)</Issuer>
          <AssetList>
        \(entries)  </AssetList>
        </AssetMap>

        """,ProjectNames.map)
        try save(Self.head+"<VolumeIndex xmlns=\"\(ns)\"><Index>1</Index></VolumeIndex>\n",ProjectNames.volume)
    }
    private enum ProjectNames { static let map = "ASSETMAP.xml",volume = "VOLINDEX.xml" }

    private func packing(_ rows:[(UUID,String,String,String,Int,String)]) -> String {
        let ns = spec.kind == .dcp ? "http://www.smpte-ra.org/schemas/429-8/2007/PKL" : "http://www.smpte-ra.org/schemas/2067-2/2016/PKL"
        let algorithm = spec.kind == .imf ? "<HashAlgorithm Algorithm=\"http://www.w3.org/2000/09/xmldsig#sha1\"/>" : ""
        let assets = rows.map { r in
            "    <Asset>\n      <Id>\(r.0.urn)</Id>\n      <AnnotationText>\(Self.escape(r.1))</AnnotationText>\n      <Hash>\(r.5)</Hash>\n      <Size>\(r.4)</Size>\n      <Type>\(r.2)</Type>\n      <OriginalFileName>\(Self.escape(r.1))</OriginalFileName>\n\(algorithm.isEmpty ? "" : "      "+algorithm+"\n")    </Asset>\n"
        }.joined()
        return Self.head+"""
        <PackingList xmlns="\(ns)">
          <Id>\(pkl.urn)</Id>
          <AnnotationText>\(Self.escape(title))</AnnotationText>
          <IssueDate>\(issued)</IssueDate>
          <Issuer>\(issuer)</Issuer>
          <Creator>Koma</Creator>
          <AssetList>
        \(assets)  </AssetList>
        </PackingList>

        """
    }

    // MARK: DCP

    private func cinemaCPL(_ hash:[UUID:String]) -> String {
        let label = Self.escape(title),z = "\(Int(canvas.width)) \(Int(canvas.height))"
        // Bv2.1 が長編に求める「絵が見え始める・終わるコマ」
        let ending = max(0,frames-1)
        func area(_ tag:String,_ s:CGSize) -> String {
            "            <meta:\(tag)><meta:Width>\(Int(s.width))</meta:Width><meta:Height>\(Int(s.height))</meta:Height></meta:\(tag)>\n"
        }
        return Self.head+"""
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>\(cpl.urn)</Id>
          <AnnotationText>\(label)</AnnotationText>
          <IssueDate>\(issued)</IssueDate>
          <Issuer>\(issuer)</Issuer>
          <Creator>Koma</Creator>
          <ContentTitleText>\(label)</ContentTitleText>
          <ContentKind>\(spec.content.rawValue)</ContentKind>
          <ContentVersion>
            <Id>urn:uuid:\(UUID().lower)</Id>
            <LabelText>\(label)</LabelText>
          </ContentVersion>
          <RatingList>\(spec.rating.isEmpty ? "" : "<Rating><Agency>http://www.eirin.jp/</Agency><Label>\(Self.escape(spec.rating))</Label></Rating>")</RatingList>
          <ReelList>
            <Reel>
              <Id>\(UUID().urn)</Id>
              <AssetList>
                <MainMarkers>
                  <Id>\(UUID().urn)</Id>
                  <EditRate>\(fps.base) 1</EditRate>
                  <IntrinsicDuration>\(frames)</IntrinsicDuration>
                  <MarkerList>
                    <Marker><Label>FFOC</Label><Offset>1</Offset></Marker>
                    <Marker><Label>LFOC</Label><Offset>\(ending)</Offset></Marker>
                  </MarkerList>
                </MainMarkers>
                <MainPicture>
                  <Id>\(picture.id.urn)</Id>
                  <EditRate>\(fps.base) 1</EditRate>
                  <IntrinsicDuration>\(frames)</IntrinsicDuration>
                  <EntryPoint>0</EntryPoint>
                  <Duration>\(frames)</Duration>
                  <Hash>\(hash[picture.id] ?? "")</Hash>
                  <FrameRate>\(fps.base) 1</FrameRate>
                  <ScreenAspectRatio>\(z)</ScreenAspectRatio>
                </MainPicture>
                <MainSound>
                  <Id>\(sound.id.urn)</Id>
                  <EditRate>\(fps.base) 1</EditRate>
                  <IntrinsicDuration>\(frames)</IntrinsicDuration>
                  <EntryPoint>0</EntryPoint>
                  <Duration>\(frames)</Duration>
                  <Hash>\(hash[sound.id] ?? "")</Hash>
                  <Language>\(spec.language)</Language>
                </MainSound>
                <meta:CompositionMetadataAsset xmlns:meta="http://www.smpte-ra.org/schemas/429-16/2014/CPL-Metadata">
                  <Id>\(UUID().urn)</Id>
                  <EditRate>\(fps.base) 1</EditRate>
                  <IntrinsicDuration>\(frames)</IntrinsicDuration>
                  <meta:FullContentTitleText language="\(spec.language)">\(Self.escape(spec.title))</meta:FullContentTitleText>
                  <meta:ReleaseTerritory>\(spec.territory.uppercased())</meta:ReleaseTerritory>
                  <meta:VersionNumber>1</meta:VersionNumber>
                  <meta:Facility>\(issuer)</meta:Facility>
                  <meta:Luminance units="foot-lambert">14</meta:Luminance>
                  <meta:MainSoundConfiguration>51/L,R,C,LFE,Ls,Rs</meta:MainSoundConfiguration>
                  <meta:MainSoundSampleRate>48000 1</meta:MainSoundSampleRate>
        \(area("MainPictureStoredArea",canvas))\(area("MainPictureActiveArea",active))          <meta:ExtensionMetadataList>
                    <meta:ExtensionMetadata scope="http://isdcf.com/ns/cplmd/app">
                      <meta:Name>Application</meta:Name>
                      <meta:PropertyList>
                        <meta:Property><meta:Name>DCP Constraints Profile</meta:Name><meta:Value>SMPTE-RDD-52:2020-Bv2.1</meta:Value></meta:Property>
                      </meta:PropertyList>
                    </meta:ExtensionMetadata>
                  </meta:ExtensionMetadataList>
                </meta:CompositionMetadataAsset>
              </AssetList>
            </Reel>
          </ReelList>
        </CompositionPlaylist>

        """
    }

    // MARK: IMF

    private func masterCPL(_ hash:[UUID:String],folder:URL) throws -> String {
        let rate = "\(fps.timescale) \(fps.tick)",label = Self.escape(title)
        let encodings = (UUID(),UUID())
        let descriptors = try [(picture,encodings.0),(sound,encodings.1)].map { track,id in
            "    <EssenceDescriptor>\n      <Id>\(id.urn)</Id>\n\(try EssenceDescription.read(folder.appendingPathComponent(track.name)))\n    </EssenceDescriptor>\n"
        }.joined()
        func resource(_ t:Track,_ encoding:UUID,_ rate:String,_ length:Int) -> String {
            """
                        <Resource xsi:type="TrackFileResourceType">
                          <Id>\(UUID().urn)</Id>
                          <EditRate>\(rate)</EditRate>
                          <IntrinsicDuration>\(length)</IntrinsicDuration>
                          <EntryPoint>0</EntryPoint>
                          <SourceDuration>\(length)</SourceDuration>
                          <RepeatCount>1</RepeatCount>
                          <SourceEncoding>\(encoding.urn)</SourceEncoding>
                          <TrackFileId>\(t.id.urn)</TrackFileId>
                          <Hash>\(hash[t.id] ?? "")</Hash>
                          <HashAlgorithm Algorithm="http://www.w3.org/2000/09/xmldsig#sha1"/>
                        </Resource>
            """
        }
        return Self.head+"""
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/2067-3/2016" xmlns:cc="http://www.smpte-ra.org/schemas/2067-2/2016" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
          <Id>\(cpl.urn)</Id>
          <Annotation>\(label)</Annotation>
          <IssueDate>\(issued)</IssueDate>
          <Issuer>\(issuer)</Issuer>
          <Creator>Koma</Creator>
          <ContentTitle>\(label)</ContentTitle>
          <ContentKind>\(spec.content.rawValue)</ContentKind>
          <ContentVersionList><ContentVersion><Id>\(UUID().urn)</Id><LabelText>Original</LabelText></ContentVersion></ContentVersionList>
          <EssenceDescriptorList>
        \(descriptors)  </EssenceDescriptorList>
          <CompositionTimecode>
            <TimecodeDropFrame>0</TimecodeDropFrame>
            <TimecodeRate>\(fps.base)</TimecodeRate>
            <TimecodeStartAddress>00:00:00:00</TimecodeStartAddress>
          </CompositionTimecode>
          <EditRate>\(rate)</EditRate>
          <LocaleList><Locale><Annotation>\(spec.language)</Annotation><LanguageList><Language>\(spec.language)</Language></LanguageList><RegionList><Region>\(spec.territory.uppercased())</Region></RegionList></Locale></LocaleList>
          <ExtensionProperties>
            <cc:ApplicationIdentification>http://www.smpte-ra.org/schemas/2067-21/2016</cc:ApplicationIdentification>
          </ExtensionProperties>
          <SegmentList>
            <Segment>
              <Id>\(UUID().urn)</Id>
              <SequenceList>
                <cc:MainImageSequence>
                  <Id>\(UUID().urn)</Id>
                  <TrackId>\(UUID().urn)</TrackId>
                  <ResourceList>
        \(resource(picture,encodings.0,rate,frames))
                  </ResourceList>
                </cc:MainImageSequence>
                <cc:MainAudioSequence>
                  <Id>\(UUID().urn)</Id>
                  <TrackId>\(UUID().urn)</TrackId>
                  <ResourceList>
        \(resource(sound,encodings.1,"48000 1",samples))
                  </ResourceList>
                </cc:MainAudioSequence>
              </SequenceList>
            </Segment>
          </SegmentList>
        </CompositionPlaylist>

        """
    }
    static func digest(_ url:URL,_ flag:MediaWork.Cancellation) throws -> String {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var hash = Insecure.SHA1()
        while true {
            try flag.check()
            let more = try autoreleasepool { () -> Bool in
                guard let d = try file.read(upToCount:8*1024*1024),!d.isEmpty else { return false }
                hash.update(data:d);return true
            }
            if !more { break }
        }
        return Data(hash.finalize()).base64EncodedString()
    }
}
