import CoreGraphics
import Foundation

/// Puts recognized lines into reading order, column-aware:
/// 1. Lines become blocks (a paragraph in one column): the next line just below, overlapping horizontally, similar
///    height. A line under two side-by-side blocks starts its own block, so a footer doesn't glue two columns together.
/// 2. Blocks are ordered by a recursive XY cut: split at horizontal gaps that cross the whole region first (header,
///    body, footer bands), then at vertical gaps (columns, left to right), else top to bottom.
/// 3. Text: lines of a block one per line, a blank line between blocks unless they follow at line distance; two
///    one-line blocks on the same row ("Total   12,00 €") stay on one line.
/// Tables with tight rows read column by column (like Tesseract), because their cells stack into blocks.
enum ReadingOrder {
    /// A line in pixel space, origin top left (y grows downwards), deskewed.
    struct Item: Equatable, Sendable {
        var text: String
        var rect: CGRect
    }

    struct Block: Equatable {
        var items: [Item]
        var rect: CGRect

        init(_ item: Item) {
            items = [item]
            rect = item.rect
        }

        mutating func append(_ item: Item) {
            items.append(item)
            rect = rect.union(item.rect)
        }
    }

    static func text(_ lines: [OCR.Line], imageSize: CGSize) -> String {
        text(order(blocks(items(lines, imageSize: imageSize))))
    }

    /// Vision's normalized corners (origin bottom left) → pixel rects with y downwards, rotated by the page's median
    /// line angle so a slightly crooked photo still has straight rows.
    static func items(_ lines: [OCR.Line], imageSize: CGSize) -> [Item] {
        func pixel(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x * imageSize.width, y: (1 - point.y) * imageSize.height)
        }
        let angles = lines.map { line -> CGFloat in
            let a = pixel(line.bottomLeft), b = pixel(line.bottomRight)
            return atan2(b.y - a.y, b.x - a.x)
        }.sorted()
        let skew = angles.isEmpty ? 0 : angles[angles.count / 2]
        let unskew = abs(skew) < .pi / 9
            ? CGAffineTransform(translationX: imageSize.width / 2, y: imageSize.height / 2)
                .rotated(by: -skew).translatedBy(x: -imageSize.width / 2, y: -imageSize.height / 2)
            : .identity
        return lines.map { line in
            let corners = [line.topLeft, line.topRight, line.bottomLeft, line.bottomRight].map { pixel($0).applying(unskew) }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            return Item(text: line.text, rect: CGRect(x: xs.min()!, y: ys.min()!,
                                                      width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!))
        }
    }

    static func blocks(_ items: [Item]) -> [Block] {
        var blocks: [Block] = []
        for item in items.sorted(by: { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }) {
            let candidates = blocks.indices.filter { continues(blocks[$0].items.last!, with: item) }
            // Under two blocks that sit side by side (a full-width line below two columns): a block of its own.
            let sideBySide = candidates.contains { a in
                candidates.contains { b in a != b && !overlapsHorizontally(blocks[a].items.last!.rect, blocks[b].items.last!.rect) }
            }
            if !sideBySide, let best = candidates.min(by: { gap(blocks[$0].items.last!, item) < gap(blocks[$1].items.last!, item) }) {
                blocks[best].append(item)
            } else {
                blocks.append(Block(item))
            }
        }
        return blocks
    }

    /// `next` is the following line of the paragraph `last` ends: just below it (not beside it, not a blank line
    /// further down), overlapping it horizontally, about the same height (a heading is its own block).
    static func continues(_ last: Item, with next: Item) -> Bool {
        let a = last.rect, b = next.rect
        let distance = gap(last, next)
        guard distance >= -0.5 * min(a.height, b.height), distance <= 0.8 * max(a.height, b.height) else { return false }
        let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        guard overlap > 0.3 * min(a.width, b.width) else { return false }
        return max(a.height, b.height) <= 1.5 * min(a.height, b.height)
    }

    static func gap(_ upper: Item, _ lower: Item) -> CGFloat { lower.rect.minY - upper.rect.maxY }

    static func overlapsHorizontally(_ a: CGRect, _ b: CGRect) -> Bool { min(a.maxX, b.maxX) > max(a.minX, b.minX) }

    /// Recursive XY cut: rows first (gaps across the whole region), then columns, then top to bottom.
    static func order(_ blocks: [Block]) -> [Block] {
        guard blocks.count > 1 else { return blocks }
        for alongY in [true, false] {
            let groups = split(blocks, alongY: alongY)
            if groups.count > 1 { return groups.flatMap(order) }
        }
        return blocks.sorted { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
    }

    /// Groups separated by an empty band: rows (along y) or columns (along x), in reading direction.
    static func split(_ blocks: [Block], alongY: Bool) -> [[Block]] {
        let low = { (block: Block) in alongY ? block.rect.minY : block.rect.minX }
        let high = { (block: Block) in alongY ? block.rect.maxY : block.rect.maxX }
        var groups: [[Block]] = []
        var end = -CGFloat.infinity
        for block in blocks.sorted(by: { low($0) < low($1) }) {
            if groups.isEmpty || low(block) > end {
                groups.append([block])
            } else {
                groups[groups.count - 1].append(block)
            }
            end = max(end, high(block))
        }
        return groups
    }

    static func text(_ blocks: [Block]) -> String {
        var text = ""
        for (index, block) in blocks.enumerated() {
            if index > 0 { text += separator(blocks[index - 1], block) }
            text += block.items.map(\.text).joined(separator: "\n")
        }
        return text
    }

    static func separator(_ previous: Block, _ next: Block) -> String {
        let a = previous.items.last!.rect, b = next.items.first!.rect
        if previous.items.count == 1, next.items.count == 1, b.minX > a.maxX,
           min(a.maxY, b.maxY) - max(a.minY, b.minY) >= 0.5 * min(a.height, b.height) {
            // Same row: a word gap stays a space, a wide one (label and amount) becomes a tab.
            return b.minX - a.maxX < 2 * max(a.height, b.height) ? " " : "\t"
        }
        let gap = b.minY - a.maxY
        return gap >= 0 && gap <= 0.8 * max(a.height, b.height) ? "\n" : "\n\n"
    }
}
