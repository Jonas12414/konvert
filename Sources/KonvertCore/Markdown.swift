import AppKit

/// Markdown → styled NSAttributedString. Foundation parses the syntax but only records block
/// structure as presentation intents; this walks the runs and turns those into fonts, bullets,
/// indents and line breaks.
enum Markdown {
    static let bodySize: CGFloat = 11
    static let headerSizes: [CGFloat] = [22, 17, 14, 12, 11, 11]
    static let linkColor = NSColor(srgbRed: 0, green: 0.36, blue: 0.85, alpha: 1)

    static func render(_ source: String, baseURL: URL? = nil) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        let body = NSFont.systemFont(ofSize: bodySize)
        guard let parsed = try? AttributedString(markdown: source, options: options, baseURL: baseURL) else {
            return NSAttributedString(string: source, attributes: [.font: body, .foregroundColor: NSColor.black])
        }

        let output = NSMutableAttributedString()
        var previousIntent: PresentationIntent?
        var previousListItem: Int?
        var tables = Tables()

        for run in parsed.runs {
            let intent = run.presentationIntent
            let kinds = intent?.components ?? []
            var attributes = blockAttributes(for: kinds)
            if let cell = tables.cell(for: kinds) {
                let style = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                    ?? NSMutableParagraphStyle()
                style.textBlocks = [cell]
                style.paragraphSpacing = 0
                attributes[.paragraphStyle] = style
                if cell.startingRow > 0 { attributes[.font] = NSFont.systemFont(ofSize: bodySize - 1) }
            }

            if output.length > 0, intent != previousIntent {
                output.append(NSAttributedString(string: "\n", attributes: attributes))
            }
            let listItem = kinds.first { if case .listItem = $0.kind { true } else { false } }
            if let listItem, listItem.identity != previousListItem {
                output.append(NSAttributedString(string: marker(for: listItem, in: kinds) + "\t", attributes: attributes))
            }
            previousIntent = intent
            previousListItem = listItem?.identity

            applyInline(run.inlinePresentationIntent, link: run.link, to: &attributes)
            var text = String(parsed[run.range].characters)
            if kinds.contains(where: { if case .codeBlock = $0.kind { true } else { false } }) {
                while text.hasSuffix("\n") { text.removeLast() }
                output.append(codeLines(text, attributes: attributes))
            } else {
                output.append(NSAttributedString(string: text, attributes: attributes))
            }
        }
        return output
    }

    static func blockAttributes(for kinds: [PresentationIntent.IntentType]) -> [NSAttributedString.Key: Any] {
        var font = NSFont.systemFont(ofSize: bodySize)
        var color = NSColor.black
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.2
        style.paragraphSpacing = 6

        var listDepth = 0
        for component in kinds {
            switch component.kind {
            case .header(let level):
                font = .boldSystemFont(ofSize: headerSizes[min(max(level, 1), 6) - 1])
                style.paragraphSpacingBefore = level <= 2 ? 14 : 8
            case .codeBlock:
                font = .monospacedSystemFont(ofSize: 9.5, weight: .regular)
                style.lineHeightMultiple = 1.1
                style.paragraphSpacing = 0
            case .blockQuote:
                style.headIndent += 16
                style.firstLineHeadIndent += 16
                color = NSColor(calibratedWhite: 0.35, alpha: 1)
            case .orderedList, .unorderedList:
                listDepth += 1
            case .tableHeaderRow:
                font = .boldSystemFont(ofSize: bodySize)
            default:
                break
            }
        }
        if listDepth > 0 {
            let indent = CGFloat(listDepth) * 20
            style.headIndent = indent
            style.firstLineHeadIndent = indent - 16
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            style.paragraphSpacing = 2
        }
        return [.font: font, .foregroundColor: color, .paragraphStyle: style]
    }

    /// A grey code box built from one text block per line: TextKit can break between lines,
    /// while a single block taller than a page would never finish layout.
    static func codeLines(_ code: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let lines = code.components(separatedBy: "\n")
        let result = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let block = NSTextBlock()
            block.backgroundColor = NSColor(calibratedWhite: 0.95, alpha: 1)
            block.setValue(100, type: .percentageValueType, for: .width) // without a width TextKit skips the background
            block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
            block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxX)
            block.setWidth(index == 0 ? 6 : 0, type: .absoluteValueType, for: .padding, edge: .minY)
            block.setWidth(index == lines.count - 1 ? 6 : 0, type: .absoluteValueType, for: .padding, edge: .maxY)
            let style = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            style.textBlocks = [block]
            if index == lines.count - 1 { style.paragraphSpacing = 6 }
            var lineAttributes = attributes
            lineAttributes[.paragraphStyle] = style
            let terminator = index == lines.count - 1 ? "" : "\n"
            result.append(NSAttributedString(string: (line.isEmpty ? " " : line) + terminator, attributes: lineAttributes))
        }
        return result
    }

    static func applyInline(_ inline: InlinePresentationIntent?, link: URL?, to attributes: inout [NSAttributedString.Key: Any]) {
        var font = attributes[.font] as? NSFont ?? .systemFont(ofSize: bodySize)
        if let inline {
            if inline.contains(.stronglyEmphasized) { font = font.adding(.bold) }
            if inline.contains(.emphasized) { font = font.adding(.italic) }
            if inline.contains(.code) {
                font = .monospacedSystemFont(ofSize: font.pointSize * 0.9, weight: .regular)
                attributes[.backgroundColor] = NSColor(calibratedWhite: 0.93, alpha: 1)
            }
            if inline.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
        }
        if let link {
            attributes[.link] = link
            attributes[.foregroundColor] = linkColor
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        attributes[.font] = font
    }

    /// "1." for ordered lists (by the innermost list), "•" otherwise.
    static func marker(for item: PresentationIntent.IntentType, in kinds: [PresentationIntent.IntentType]) -> String {
        let innermostList = kinds.first { component in
            switch component.kind {
            case .orderedList, .unorderedList: true
            default: false
            }
        }
        if case .orderedList = innermostList?.kind, case .listItem(let ordinal) = item.kind {
            return "\(ordinal)."
        }
        return "•"
    }
}

/// Builds real NSTextTables for Markdown tables: one table per table intent, one cell block
/// per cell (shared by the cell's inline runs), rows numbered in order of appearance.
struct Tables {
    private var tables: [Int: NSTextTable] = [:]
    private var cells: [Int: NSTextTableBlock] = [:]
    private var rows: [Int: [Int: Int]] = [:] // table identity → row identity → row index

    mutating func cell(for kinds: [PresentationIntent.IntentType]) -> NSTextTableBlock? {
        var cellComponent: PresentationIntent.IntentType?, rowComponent: PresentationIntent.IntentType?
        var tableComponent: PresentationIntent.IntentType?, column = 0, columns = 1, isHeader = false
        for component in kinds {
            switch component.kind {
            case .tableCell(let index): cellComponent = component; column = index
            case .tableHeaderRow: rowComponent = component; isHeader = true
            case .tableRow: rowComponent = component
            case .table(let tableColumns): tableComponent = component; columns = max(tableColumns.count, 1)
            default: break
            }
        }
        guard let cellComponent, let rowComponent, let tableComponent else { return nil }
        if let cell = cells[cellComponent.identity] { return cell }

        let table = tables[tableComponent.identity] ?? {
            let table = NSTextTable()
            table.numberOfColumns = columns
            table.collapsesBorders = true
            table.setValue(100, type: .percentageValueType, for: .width)
            return table
        }()
        tables[tableComponent.identity] = table
        var rowIndexes = rows[tableComponent.identity] ?? [:]
        let row = rowIndexes[rowComponent.identity] ?? rowIndexes.count
        rowIndexes[rowComponent.identity] = row
        rows[tableComponent.identity] = rowIndexes

        let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        cell.setWidth(0.5, type: .absoluteValueType, for: .border)
        cell.setBorderColor(NSColor(calibratedWhite: 0.78, alpha: 1))
        cell.setWidth(5, type: .absoluteValueType, for: .padding)
        if isHeader { cell.backgroundColor = NSColor(calibratedWhite: 0.94, alpha: 1) }
        cells[cellComponent.identity] = cell
        return cell
    }
}

extension NSFont {
    func adding(_ traits: NSFontDescriptor.SymbolicTraits) -> NSFont {
        let descriptor = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits))
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}
