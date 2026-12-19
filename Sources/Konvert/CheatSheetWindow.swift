import KonvertCore
import SwiftUI

/// T17u: menu bar → "How to use Konvert…". Everything comes from `CheatSheet.make` (the format and tool catalogs, the
/// Finder services, the key tables the tests check against the parsers), so it can't fall behind the app.
struct CheatSheetView: View {
    let sheet: CheatSheet
    /// The window scrolls; the snapshot draws everything at full height.
    var scrolls = true

    private let width: CGFloat = 700
    /// Fixed column widths: wrapped text in a `Grid` otherwise misreports its height (the snapshot cut off top and
    /// bottom). Inner width = 700 − 2 × 24 padding.
    private var inner: CGFloat { width - 48 }

    var body: some View {
        if scrolls {
            ScrollView { content }
                .frame(width: width, height: 640)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("How to use Konvert").font(.title.bold())
            group(sheet.waysIn)
            VStack(alignment: .leading, spacing: 8) {
                Text("What each kind of file gets").font(.headline)
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 10) {
                    ForEach(sheet.kinds) { kind in
                        GridRow {
                            Text(kind.title)
                                .font(.callout.weight(.semibold))
                                .frame(width: 150, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                line("Formats", kind.formats)
                                line("Tools", kind.tools)
                            }
                            .frame(width: inner - 24 - 150 - 14, alignment: .leading)
                        }
                        if kind.id != sheet.kinds.last?.id {
                            Divider().gridCellUnsizedAxes(.horizontal)
                        }
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
                Text(sheet.kindsNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: inner, alignment: .leading)
            }
            ForEach(sheet.groups) { group($0) }
            Text("This list is made from Konvert's own catalogs, so it shows what this Mac's Konvert offers: "
                 + "\(Set(sheet.kinds.flatMap(\.formats)).count) formats and \(Set(sheet.kinds.flatMap(\.tools)).count) tools.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: width, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func line(_ title: String, _ names: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)
            Text(names.isEmpty ? "–" : names.joined(separator: " · "))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: inner - 24 - 150 - 14 - 60, alignment: .leading)
        }
    }

    private func group(_ group: CheatSheet.Group) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(group.title).font(.headline)
                if let note = group.note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(group.shortcuts) { shortcut in
                    GridRow {
                        Text(shortcut.keys)
                            .font(.system(.callout, design: .rounded).weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.14)))
                            .frame(width: 200, alignment: .leading)
                        Text(shortcut.action)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: inner - 200 - 14, alignment: .leading)
                    }
                }
            }
        }
    }
}
