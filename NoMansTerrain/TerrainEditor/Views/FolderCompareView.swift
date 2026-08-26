import NoMansTerrainCore
import SwiftUI

/// A folder's "Compare All" sheet: every slot's Min and Max file as rows (62 when the folder is
/// full), against the fields picked with "Add to Compare" in the terrain editor.
///
/// Read-only by design — this is for seeing where templates diverge, not for editing. Columns are
/// added and removed from the editor's field rows, so there is no picker sidebar here.
struct FolderCompareView: View {
    let folder: TerrainSettingsFolder
    let store: CompareColumnStore
    /// Returns to the folder grid.
    let onBack: () -> Void
    /// Double-clicking a cell opens that slot's terrain at the section and tab holding the field.
    /// `column` is nil when the slot's name was double-clicked, meaning "just open it".
    let onOpen: (Int, CompareColumn?) -> Void

    /// One rendered line: a slot's Min or Max file.
    private struct Row: Identifiable {
        let id: String
        let slotOrder: Int
        let slotName: String
        let limit: String
        let data: TkVoxelGeneratorData
        let isMin: Bool
        let isOffset: Bool
        
        var category: Category {
            if slotName.contains("Purple") { .purple }
            else if slotName.contains("Prime") { .prime }
            else { .original }
        }
        
        enum Category {
            case purple
            case prime
            case original
        }
    }

    /// Decoded once when the view appears — never per render. Each slot's terrain has to be
    /// assembled from its per-section columns, which is far too costly to repeat while scrolling.
    @State private var rows: [Row] = []
    @State private var isLoading = true

    private let labelWidth: CGFloat = 210
    private let limitWidth: CGFloat = 54
    private let valueWidth: CGFloat = 130
    /// Rows are a fixed height so the frozen pane and the scrolling pane line up exactly — their
    /// cells use different fonts and would otherwise disagree by a point or two per row.
    private let rowHeight: CGFloat = 22

    /// How far the value pane is scrolled horizontally, mirrored onto the column headers so they
    /// track the columns they title. One-way: the header itself never scrolls, so there is no
    /// feedback loop to damp.
    @State private var scrollX: CGFloat = 0
    /// The value pane's viewport width, used to clip the header titles to exactly that region.
    @State private var viewportWidth: CGFloat = 0

    private var frozenWidth: CGFloat { labelWidth + limitWidth }

    private var columns: [CompareColumn] { store.columns }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if isLoading {
                ProgressView("Reading slots…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if columns.isEmpty {
                emptyState
            } else {
                grid
            }
        }
        .task { await load() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button(action: onBack) {
                Label("Back", systemImage: "chevron.left")
            }
            Text("Compare All — \(folder.name)")
                .font(.headline)
            Spacer()
            Text("\(rows.count) files · \(columns.count) field\(columns.count == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Fields to Compare", systemImage: "tablecells")
        } description: {
            Text("Open a terrain in this folder and switch on \"Add to Compare\" beside any field to add it as a column here.")
        }
    }

    // MARK: - Grid

    /// Two panes side by side: slot identity on the left, which never moves horizontally, and the
    /// values on the right inside a horizontal scroll view. Both sit in the *same* vertical scroll
    /// view, so vertical scrolling keeps them aligned for free.
    ///
    /// Two SwiftUI traps to respect when touching this:
    ///  - `LazyVStack` is greedy in its cross axis, so a lazy frozen pane swallows all remaining
    ///    width and shoves the values off to the right. The frozen pane is a plain `VStack`.
    ///  - `Divider()` inside an `HStack` stretches to the tallest sibling, which turns the header
    ///    into a full-height band. The vertical rules here are fixed-width overlays instead.
    private var grid: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow
            Divider()
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    frozenColumn
                        .frame(width: frozenWidth, alignment: .leading)
                        .overlay(alignment: .trailing) { verticalRule }
                    ScrollView(.horizontal) {
                        valueColumns
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
                        scrollX = x
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.width } action: { _, w in
                        viewportWidth = w
                    }
                }
            }
        }
        .padding(.leading)
    }

    /// The frozen top-left corner plus the column titles, shifted to match the value pane. The
    /// titles are clipped to the value pane's exact viewport width, or they would slide out over
    /// the corner as you scroll right.
    private var headerRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                headerText("Slot", width: labelWidth)
                headerText("File", width: limitWidth)
            }
            .frame(width: frozenWidth, alignment: .leading)
            .overlay(alignment: .trailing) { verticalRule }
            HStack(spacing: 0) {
                ForEach(columns) { column in
                    cellText(TerrainCompare.title(for: column), width: valueWidth, header: true)
                }
            }
            .offset(x: -scrollX)
            .frame(width: viewportWidth, alignment: .leading)
            .clipped()
        }
        .padding(.vertical, 6)
    }

    private var frozenColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                HStack(spacing: 0) {
                    Text(row.slotName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .frame(width: labelWidth, alignment: .leading)
                    Text(row.limit)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: limitWidth, alignment: .leading)
                }
                .frame(height: rowHeight)
                .background(rowBackgroundColor(isOffset: row.isOffset, category: row.category))
                .contentShape(.rect)
                .onTapGesture(count: 2) { onOpen(row.slotOrder, nil) }
                .help("Double-click to open \(row.slotName)")
                Divider()
            }
        }
    }

    private var valueColumns: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                HStack(spacing: 0) {
                    ForEach(columns) { column in
                        let value = TerrainCompare.value(of: column, in: row.data)
                        Text(value ?? "—")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(value == nil ? .quaternary : .primary)
                            .lineLimit(1)
                            .frame(width: valueWidth, alignment: .trailing)
                            .padding(.horizontal, 4)
                            .contentShape(.rect)
                            .onTapGesture(count: 2) { onOpen(row.slotOrder, column) }
                            .help("Double-click to edit \(TerrainCompare.qualifiedTitle(for: column)) in \(row.slotName)")
                    }
                }
                .frame(height: rowHeight)
                .background(rowBackgroundColor(isOffset: row.isOffset, category: row.category))
                Divider()
            }
        }
    }

    private var verticalRule: some View {
        Rectangle().fill(.separator).frame(width: 1)
    }

    /// Corner titles carry no extra padding so the corner is exactly `frozenWidth` — any wider and
    /// it overflows its frame and the labels drift out from under the column they head.
    private func headerText(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(width: width, alignment: .leading)
    }

    private func rowBackgroundColor(isOffset: Bool, category: Row.Category) -> Color {
        switch (isOffset, category) {
        case (true, .purple):
            .purple.opacity(0.3)
        case (true, .prime):
            .brown.opacity(0.3)
        case (true, .original):
            .secondary.opacity(0.3)
        case (false, .purple):
            .purple.opacity(0.15)
        case (false, .prime):
            .brown.opacity(0.15)
        case (false, .original):
            .clear
        }
    }

    private func cellText(_ text: String, width: CGFloat, align: Alignment = .center, header: Bool = false) -> some View {
        Text(text)
            .font(header ? .caption2.weight(.semibold) : .callout)
            .foregroundStyle(header ? .secondary : .primary)
            .lineLimit(3)
            .frame(width: width, alignment: align)
            .padding(.horizontal, 4)
    }

    // MARK: - Loading

    private func load() async {
        guard rows.isEmpty else { return }
        var built: [Row] = []
        var isOffset = false;
        for slot in folder.orderedSlots {
            guard let terrain = slot.terrain else { continue }
            isOffset.toggle()
            let name = "\(slot.preset?.displayName ?? "Slot \(slot.presetOrder + 1)") — \(terrain.name)"
            built.append(Row(id: "\(slot.presetOrder)-min", slotOrder: slot.presetOrder, slotName: name, limit: "Min",
                             data: terrain.sendableMin, isMin: true, isOffset: isOffset))
            built.append(Row(id: "\(slot.presetOrder)-max", slotOrder: slot.presetOrder, slotName: name, limit: "Max",
                             data: terrain.sendableMax, isMin: false, isOffset: isOffset))
        }
        rows = built
        isLoading = false
    }
}
