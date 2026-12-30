import CoreText
import Foundation
import KomaCore
import NaturalLanguage

public enum VariableType {
    public static func axes(_ name:String) -> [FontAxis] {
        let font = CTFontCreateWithName(name as CFString,100,nil)
        guard let array = CTFontCopyVariationAxes(font) as? [[String:Any]] else { return [] }
        let current = CTFontCopyVariation(font) as? [NSNumber:NSNumber]
        return array.compactMap { item in
            guard let id = item[kCTFontVariationAxisIdentifierKey as String] as? NSNumber,
                  let minimum = item[kCTFontVariationAxisMinimumValueKey as String] as? NSNumber,
                  let maximum = item[kCTFontVariationAxisMaximumValueKey as String] as? NSNumber,
                  let normal = item[kCTFontVariationAxisDefaultValueKey as String] as? NSNumber else { return nil }
            let label = (item[kCTFontVariationAxisNameKey as String] as? String) ?? String(id.uint32Value)
            let value = FontAxis(id.uint32Value,name:label,lower:minimum.doubleValue,upper:maximum.doubleValue,
                               base:(current?[id] ?? normal).doubleValue)
            return value.valid ? value:nil
        }
    }
    static func face(_ original:CTFont,_ parameters:[UInt32:Double]) -> CTFont {
        var desc = CTFontCopyFontDescriptor(original)
        for (id,value) in parameters.sorted(by:{ $0.key < $1.key }) {
            desc = CTFontDescriptorCreateCopyWithVariation(desc,NSNumber(value:id),value)
        }
        return CTFontCreateWithFontDescriptor(desc,CTFontGetSize(original),nil)
    }
}

extension TitleRenderer {
    struct Address {
        var character = 0,ink = 0,word = 0,line = 0
        var span:Int?
        subscript(unit:GlyphAnimation.Unit) -> Int {
            switch unit {
            case .characters: character
            case .ink: ink
            case .words: word
            case .lines: line
            }
        }
    }
    struct SourceGlyph {
        let address:Address
        let font:CTFont
        let glyph:CGGlyph
    }
    struct Spelling {
        let addresses:[[Address]]
        let counts:Address
        /// CT runs use UTF-16 offsets. Assign every code unit in an extended
        /// grapheme the same address, including marks and emoji sequences.
        init(lines:[String],spans:[TypeSpan]) {
            var lookup = [[Address]](),counter = Address()
            let tokenizer = NLTokenizer(unit:.word)
            for (row,line) in lines.enumerated() {
                var table = [Address]()
                tokenizer.string = line
                var tokens = tokenizer.tokens(for:line.startIndex..<line.endIndex)
                if tokens.isEmpty && !line.isEmpty { tokens = [line.startIndex..<line.endIndex] }
                var word = 0
                for i in line.indices {
                    let ch = line[i]
                    while word+1 < tokens.count && i >= tokens[word+1].lowerBound { word += 1 }
                    let span = spans.indices.last(where:{spans[$0].matches(counter.character)})
                    let address = Address(character:counter.character,ink:ch.isWhitespace ? -1:counter.ink,
                                          word:counter.word+word,line:row,span:span)
                    table.append(contentsOf:repeatElement(address,count:String(ch).utf16.count))
                    counter.character += 1
                    if !ch.isWhitespace { counter.ink += 1 }
                }
                counter.word += tokens.count;counter.line += 1
                lookup.append(table)
            }
            addresses = lookup;counts = counter
        }
        func at(_ row:Int,_ index:Int) -> Address? {
            guard addresses.indices.contains(row),addresses[row].indices.contains(index) else { return nil }
            return addresses[row][index]
        }
    }
}
