import Foundation

public struct SubtitleCue: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    public var speaker: String?
    public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }
}

public enum SubRip {
    public static func parse(_ source: String) -> [SubtitleCue] {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "")
        return normalized.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let k = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let parts = lines[k].components(separatedBy: "-->")
            guard parts.count == 2, let a = time(parts[0]), let b = time(parts[1]), b > a, a >= 0, b <= 2_000_000 else { return nil }
            let text = lines[(k + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            return text.isEmpty ? nil : SubtitleCue(start: a, end: b, text: text)
        }
    }

    public static func format(_ cues: [SubtitleCue]) -> String {
        cues.enumerated().map { i, c in "\(i + 1)\n\(stamp(c.start)) --> \(stamp(c.end))\n\(c.text)\n" }.joined(separator: "\n")
    }

    private static func time(_ raw: String) -> Double? {
        let token = raw.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        let fields = token.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences:false)
        let parts = fields.compactMap { Double($0) }
        guard (2...3).contains(parts.count), fields.count == parts.count, parts.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    private static func stamp(_ s: Double) -> String {
        let ms = Int((s * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    /// 長い文を字幕として読みやすい長さに分ける（日本語は句読点と助詞の後ろを優先）
    public static func wrap(_ text: String, limit: Int = 18) -> String {
        guard text.count > limit, !text.contains("\n") else { return text }
        let chars = Array(text)
        let center = chars.count / 2
        let good: Set<Character> = ["、", "。", "！", "？", " ", "は", "が", "を", "に", "で", "と", "も", "の", ",", "."]
        var best = center
        var score = Int.max
        for i in 1..<chars.count {
            let penalty = abs(i - center) * 2 + (good.contains(chars[i - 1]) ? 0 : 9) + ("、。".contains(chars[i - 1]) ? -4 : 0)
            if penalty < score { score = penalty; best = i }
        }
        return String(chars[..<best]).trimmingCharacters(in: .whitespaces) + "\n" + String(chars[best...]).trimmingCharacters(in: .whitespaces)
    }
}
