import AppKit
import NoteCore

@MainActor
final class MeetingTextDocument {
    private var content: ReadingContent?
    private var bodies: [NSRange] = []

    func update(_ storage: NSTextStorage, with next: ReadingContent) -> Bool {
        guard content != next else { return false }
        var prefix = 0
        if case .transcript(let old) = content, case .transcript(let new) = next {
            // Hex can revise recent turns as well as append new ones.
            while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        }
        let start = prefix == 0 ? 0 : bodies[prefix - 1].upperBound
        bodies.removeSubrange(prefix...)
        let suffix = NSMutableAttributedString()
        switch next {
        case .transcript(let segments):
            for segment in segments.dropFirst(prefix) {
                let time = MarkdownCodec.formatTimestamp(offsetMs: segment.offsetMs)
                let header = (bodies.isEmpty ? "" : "\n") + time + "\t"
                suffix.append(NSAttributedString(string: header, attributes: Self.timeStyle))
                suffix.append(NSAttributedString(string: segment.speaker + "\n", attributes: Self.speakerStyle))
                bodies.append(NSRange(location: start + suffix.length, length: segment.text.utf16.count))
                suffix.append(NSAttributedString(string: segment.text, attributes: Self.speechStyle))
            }
        case .markdown(let rows), .plainText(let rows):
            for row in rows {
                if !bodies.isEmpty { suffix.append(NSAttributedString(string: "\n")) }
                let line = Self.styled(row)
                bodies.append(NSRange(location: suffix.length, length: line.length))
                suffix.append(line)
            }
        }
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: suffix)
        content = next
        return true
    }

    func range(for match: SearchResults.Match) -> NSRange {
        NSRange(location: bodies[match.segmentIndex].location + match.range.location, length: match.range.length)
    }

    private static let header: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .left, location: 80)]
        style.headIndent = 80
        style.paragraphSpacing = 4
        return style
    }()
    private static let timeStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: header
    ]
    private static let speakerStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
        .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: header
    ]
    private static let speechStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor,
        .paragraphStyle: paragraph(indent: 80)
    ]

    private static func paragraph(indent: CGFloat = 0, heading: Bool = false) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        style.lineSpacing = 4
        style.paragraphSpacing = 12
        style.paragraphSpacingBefore = heading ? 10 : 0
        return style
    }

    private static func styled(_ row: ReadingParagraph) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: NSAttributedString(row.text))
        let font = NSFont.preferredFont(forTextStyle: row.isHeading ? .title3 : .body)
        let full = NSRange(location: 0, length: text.length)
        text.addAttributes([.foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph(heading: row.isHeading)], range: full)
        for run in row.text.runs {
            let intent = run.inlinePresentationIntent ?? []
            let weight: NSFont.Weight = row.isHeading || intent.contains(.stronglyEmphasized) ? .semibold : .regular
            var face = intent.contains(.code) ? NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: weight)
                : NSFont.systemFont(ofSize: font.pointSize, weight: weight)
            if intent.contains(.emphasized) { face = NSFontManager.shared.convert(face, toHaveTrait: .italicFontMask) }
            let range = NSRange(run.range, in: row.text)
            text.addAttribute(.font, value: face, range: range)
            if intent.contains(.strikethrough) {
                text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
        }
        return text
    }
}
