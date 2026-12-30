import CoreGraphics
import Foundation
import KomaCore

public enum ShotGallery {
    public struct Sample:Sendable {
        public let clip:UUID
        public let frame:Int
        public let image:CGImage
        public let stats:ColorStats
        let pixels:[ColorMath.RGB]
    }
    public enum Reference:Sendable {
        case median, shot(UUID), still(CGImage)
    }
    /// Retain underlying layers for composites. Titles and other layers above
    /// the shot do not participate in the match.
    public static func sample(_ project:Project,id:UUID,fraction:Double = 0.5,pixels:Int = 360) async throws -> Sample {
        guard let l = project.locate(id),let c = project.clip(id),c.isEnabled else { throw StudioError("対象のカットが見つかりません。") }
        var p = project
        for i in p.tracks.indices where i > l.track && p.tracks[i].kind == .video { p.tracks[i].isHidden = true }
        p.tracks[l.track].isHidden = false
        let frame = c.start+Int((Double(c.duration-1)*fraction.clamped(to:0...1)).rounded())
        let z = p.settings.size,k = min(1,Double(pixels)/max(z.width,z.height))
        let size = CGSize(width:max(2,(z.width*k/2).rounded()*2),height:max(2,(z.height*k/2).rounded()*2))
        let image = try await Exporter.still(p,frame:frame,size:size)
        let values = ColorSampler.shrink(image,to:36)
        guard !values.isEmpty else { throw StudioError("代表色を取得できません。") }
        return Sample(clip:id,frame:frame,image:image,stats:ColorStats(values),pixels:values)
    }
    public static func match(_ samples:[Sample],reference:Reference,strength:Double = 1) throws -> [UUID:GradeNode] {
        let goal:ColorStats, reach:ColorMatcher.Reach
        var keep:UUID?
        switch reference {
        case .median:
            guard samples.count > 1 else { throw StudioError("全体をそろえるには 2 カット以上選択してください。") }
            goal = ColorStats.median(samples.map(\.stats));reach = .gentle
        case .shot(let id):
            guard let shot = samples.first(where:{$0.clip == id}) else { throw StudioError("基準カットの絵を読み取れません。") }
            goal = shot.stats;reach = .full;keep = id
        case .still(let image):
            let pixels = ColorSampler.shrink(image,to:40)
            guard !pixels.isEmpty else { throw StudioError("基準の画像を読み取れません。") }
            goal = ColorStats(pixels);reach = .full
        }
        var result = [UUID:GradeNode]()
        for s in samples where s.clip != keep {
            try Task.checkCancellation()
            let target = reach == .full ? goal : s.stats.eased(toward:goal)
            let change = ColorMatcher.solve(s.pixels,base:.identity,goal:target,reach:reach)
            var node = GradeNode(.balance)
            node.label = "カットの色合わせ";node.strength = strength.clamped(to:0...1);node.adjustment = change.adjust
            result[s.clip] = node
        }
        return result
    }
    public static func apply(_ nodes:[UUID:GradeNode],to project:inout Project) throws {
        var copy = project
        for (id,var node) in nodes {
            guard let position = copy.locate(id),!copy.tracks[position.track].isLocked else { throw StudioError("変更するカットのロックを解除してください。") }
            var g = copy.clip(id)?.gradeGraph ?? ColorGraph()
            guard g.enabled else { throw StudioError("無効にしたカラーノードを含むカットがあります。そのカットを外すか、補正を有効にしてください。") }
            node.input = g.output;g.nodes.append(node)
            try g.validate()
            copy.update(id) { $0.gradeGraph = g }
        }
        project = copy
    }
}
