import NoMansTerrainCore
import SwiftUI

/// Cached, derived state for the spreadsheet's column selection.
///
/// Everything here used to be recomputed *inside the view body* — which meant it ran again for
/// every row realized during a scroll, i.e. many times per frame:
///
/// * the visible-ID set was re-parsed from the persisted comma-separated string on every access
///   (and the sidebar touched it once per toggle, ~100 times per render),
/// * the visible-column list re-filtered the whole ~100-entry registry,
/// * the sidebar's group list re-filtered the registry once *per group*,
/// * every cell re-resolved its key path through `SpreadsheetColumn.cell(for:)`, and
///   `WritableKeyPath.appending(path:)` **allocates**, so scrolling allocated key paths by the
///   hundred per frame.
///
/// All of it depends only on which columns are ticked, so it is computed once per selection
/// change and read straight out of storage afterwards.
@MainActor
@Observable
final class SpreadsheetColumnSelection {
    private static let storageKey = "terrainSpreadsheetColumns"

    static let nameWidth: CGFloat = 132
    static let typeWidth: CGFloat = 86

    /// Registry columns bucketed by group, in display order — fixed for the life of the app.
    static let groups: [Group] = TerrainSpreadsheet.groupOrder.compactMap { name in
        let cols = TerrainSpreadsheet.columns.filter { $0.group == name }
        return cols.isEmpty ? nil : Group(id: name, columns: cols)
    }

    struct Group: Identifiable {
        let id: String
        let columns: [SpreadsheetColumn]
    }

    private(set) var visibleIDs: Set<String>

    /// Visible columns in registry order.
    private(set) var columns: [SpreadsheetColumn] = []

    /// `resolvedCells[rowIndex][columnIndex]` — the concrete key-path cell for that row's model,
    /// or nil when the field doesn't exist there. Resolved once, never per render.
    private(set) var resolvedCells: [[SpreadsheetCell?]] = []

    /// Per-column width, parallel to `columns` (avoids a switch per cell per frame).
    private(set) var widths: [CGFloat] = []

    init() {
        if let raw = UserDefaults.standard.string(forKey: Self.storageKey) {
            visibleIDs = raw.isEmpty ? [] : Set(raw.split(separator: ",").map(String.init))
        } else {
            visibleIDs = TerrainSpreadsheet.defaultVisibleColumnIDs
        }
        rebuild()
    }

    func isVisible(_ id: String) -> Bool { visibleIDs.contains(id) }

    func setVisible(_ id: String, _ on: Bool) {
        if on { visibleIDs.insert(id) } else { visibleIDs.remove(id) }
        rebuild()
        // Persist in registry order so the selection round-trips predictably.
        UserDefaults.standard.set(columns.map(\.id).joined(separator: ","), forKey: Self.storageKey)
    }

    private func rebuild() {
        columns = TerrainSpreadsheet.columns.filter { visibleIDs.contains($0.id) }
        resolvedCells = TerrainSpreadsheet.rows.map { row in
            columns.map { $0.cell(for: row.base) }
        }
        widths = columns.map(Self.width)
    }

    private static func width(_ col: SpreadsheetColumn) -> CGFloat {
        switch col.kind {
        case .bool: 60
        case .int: 88
        case .double: 96
        case .string: 154
        case .choice: 154
        }
    }
}

/// The "Spreadsheet" tab: a flat, spreadsheet-like grid of all 26 layers (rows) against a
/// customizable set of fields (columns). Every field of every layer model is available; the
/// visible columns are chosen in the slide-out column sidebar. Each visible field is two columns
/// — its Min and Max value. Cells for a field absent from a row's model are grayed out. Values
/// here are edited *without* the safe-range clamp — any Double / 64-bit Int is accepted, so you
/// can deliberately push a field past its documented bounds.
struct TerrainSpreadsheetView: View {
    @Bindable var session: TerrainEditorSession

    @State private var selection = SpreadsheetColumnSelection()
    @State private var showColumnSidebar = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            controls
            grid
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // The picker floats ABOVE the grid rather than sharing an `HStack` with it. As a sibling
        // it had to negotiate width with the grid's horizontal `ScrollView` on every layout pass
        // — two flexible scroll views fighting over the same axis — and that is what locked the
        // app up the instant the panel appeared. As an overlay the grid's width never changes, so
        // opening the panel costs the grid nothing at all.
        .overlay(alignment: .trailing) {
            if showColumnSidebar {
                SpreadsheetColumnSidebar(selection: selection) { showColumnSidebar = false }
                    .frame(width: 300)
            }
        }
    }

    private var controls: some View {
        HStack {
            Button {
                showColumnSidebar.toggle()
            } label: {
                Label("Columns", systemImage: "sidebar.right")
            }
            Text("Editing here ignores the safe range — any value is allowed.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal)
    }

    // MARK: - Grid

    /// Frozen header above a vertically-scrolling body, the whole thing side-scrolling as one
    /// unit.
    ///
    /// This is deliberately NOT a single two-axis `ScrollView` with nested `LazyHStack` rows —
    /// that was tried and reverted; nested lazy stacks inside a two-axis scroll re-measure badly
    /// and were slower than the plain nested-scroll layout.
    ///
    /// The two Min/Max snapshots are read **once here** rather than per cell. Reading through
    /// `session.minDataBinding.wrappedValue` in each cell copied the entire multi-kilobyte
    /// `TkVoxelGeneratorData` just to pull one Double out of it.
    private var grid: some View {
        let minSnapshot = session.minData
        let maxSnapshot = session.maxData
        return ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                headerRow          // frozen vertically (sits above the vertical scroll)
                Divider()
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(TerrainSpreadsheet.rows.indices, id: \.self) { r in
                            rowView(r, min: minSnapshot, max: maxSnapshot)
                            Divider()
                        }
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            headerCell("Layer", width: SpreadsheetColumnSelection.nameWidth, align: .leading)
            headerCell("Layer Type", width: SpreadsheetColumnSelection.typeWidth, align: .leading)
            ForEach(selection.columns.indices, id: \.self) { c in
                let w = selection.widths[c]
                headerCell("\(selection.columns[c].title) (Min)", width: w)
                headerCell("\(selection.columns[c].title) (Max)", width: w)
            }
        }
        .padding(.vertical, 4)
    }

    private func rowView(
        _ r: Int,
        min minData: TkVoxelGeneratorData,
        max maxData: TkVoxelGeneratorData
    ) -> some View {
        let row = TerrainSpreadsheet.rows[r]
        let cells = selection.resolvedCells[r]
        return HStack(spacing: 0) {
            Text(row.name)
                .font(.subheadline.weight(.medium))
                .frame(width: SpreadsheetColumnSelection.nameWidth, alignment: .leading)
            Text(row.section.spreadsheetTypeLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: SpreadsheetColumnSelection.typeWidth, alignment: .leading)
            ForEach(cells.indices, id: \.self) { c in
                cell(cells[c], width: selection.widths[c], snapshot: minData, limit: .min)
                cell(cells[c], width: selection.widths[c], snapshot: maxData, limit: .max)
            }
        }
        .padding(.vertical, 3)
        .background(row.section.spreadsheetTint)
    }

    // MARK: - Cells

    private enum Limit { case min, max }

    /// Binding used only to *commit* an edit — never to read a value during rendering.
    private func binding(_ limit: Limit) -> Binding<TkVoxelGeneratorData> {
        limit == .min ? session.minDataBinding : session.maxDataBinding
    }

    @ViewBuilder
    private func cell(
        _ resolved: SpreadsheetCell?,
        width w: CGFloat,
        snapshot: TkVoxelGeneratorData,
        limit: Limit
    ) -> some View {
        if let resolved {
            editor(resolved, snapshot: snapshot, limit: limit)
                .frame(width: w - 4)
                .padding(.horizontal, 2)
        } else {
            // Field absent for this model → grayed, uneditable.
            Text("—")
                .font(.caption)
                .foregroundStyle(.quaternary)
                .frame(width: w, alignment: .center)
        }
    }

    /// Values are read out of the borrowed `snapshot`; only the setters touch the binding (and so
    /// only an actual edit pays for a read-modify-write of the whole terrain).
    @ViewBuilder
    private func editor(
        _ cell: SpreadsheetCell,
        snapshot: TkVoxelGeneratorData,
        limit: Limit
    ) -> some View {
        switch cell {
        case .double(let kp):
            SpreadsheetNumberField(
                value: snapshot[keyPath: kp], isInt: false,
                commit: { [binding = binding(limit)] in binding.wrappedValue[keyPath: kp] = $0 }
            )
        case .int(let kp):
            SpreadsheetNumberField(
                value: Double(snapshot[keyPath: kp]), isInt: true,
                commit: { [binding = binding(limit)] in binding.wrappedValue[keyPath: kp] = Int($0.rounded()) }
            )
        case .bool(let kp):
            let current = snapshot[keyPath: kp]
            Toggle("", isOn: Binding(
                get: { current },
                set: { [binding = binding(limit)] in binding.wrappedValue[keyPath: kp] = $0 }
            ))
            .labelsHidden()
        case .string(let kp):
            let current = snapshot[keyPath: kp]
            TextField("", text: Binding(
                get: { current },
                set: { [binding = binding(limit)] in binding.wrappedValue[keyPath: kp] = $0 }
            ))
            .textFieldStyle(.roundedBorder)
        case .choice(let get, let set, let options):
            let current = get(snapshot)
            Picker("", selection: Binding(
                get: { current },
                set: { [binding = binding(limit)] newValue in
                    var d = binding.wrappedValue
                    set(&d, newValue)
                    binding.wrappedValue = d
                }
            )) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
        }
    }

    private func headerCell(_ text: String, width: CGFloat, align: Alignment = .center) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(10)
            .frame(width: width, alignment: align)
    }

}

/// The slide-out column picker.
///
/// Deliberately a plain `ScrollView` + `LazyVStack` — not a `List`. A `List` is AppKit-backed on
/// macOS and brings table-view sizing into a hierarchy that is already fighting over width.
struct SpreadsheetColumnSidebar: View {
    let selection: SpreadsheetColumnSelection
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Columns").font(.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "sidebar.right")
                }
                .buttonStyle(.borderless)
                .help("Hide column list")
            }
            .padding([.horizontal, .top])

            Text("Show or hide each field's Min & Max columns.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal)
                .padding(.bottom, 6)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(SpreadsheetColumnSelection.groups) { group in
                        Text(group.id)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 10)

                        ForEach(group.columns) { col in
                            ColumnToggleRow(
                                id: col.id,
                                title: col.title,
                                isOn: selection.isVisible(col.id),
                                selection: selection
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
        .background(.background)
        .overlay(alignment: .leading) { Divider() }
        .shadow(color: .black.opacity(0.15), radius: 8, x: -2)
    }
}

/// One checkbox in the column sidebar.
///
/// `.focusable(false)` is LOad-BEARING, not cosmetic. Every focusable view joins the window's
/// key-view (tab) loop, and AppKit rebuilds that loop from the toolbar during layout
/// (`NSToolbarView._computeToolbarItemKeyboardLoop` -> `NSView._setDefaultKeyViewLoop`). With
/// ~105 focusable rows added at once, that traversal pegged the main thread every display cycle
/// and the whole app hard-locked the instant this panel opened. Verified by sampling: with the
/// panel open the main thread went from 100% inside the key-view walk to 100% idle. The rows are
/// still fully clickable — they just do not take keyboard focus.
///
/// Also deliberately not a `Toggle` with `.toggleStyle(.checkbox)`: measured ~100ms to render this
/// list versus ~30ms for a plain button row, a cost paid on every render pass.
///
/// `Equatable` (and holding no closure, which would defeat it) lets SwiftUI skip rows whose
/// state did not change.
struct ColumnToggleRow: View, Equatable {
    let id: String
    let title: String
    let isOn: Bool
    let selection: SpreadsheetColumnSelection

    static func == (lhs: ColumnToggleRow, rhs: ColumnToggleRow) -> Bool {
        lhs.id == rhs.id && lhs.isOn == rhs.isOn
    }

    var body: some View {
        Button {
            selection.setVisible(id, !isOn)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                Text(title)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

/// A number cell that accepts **any** Double / Int (no safe-range clamp). Commits on Return or
/// focus-loss; mirrors external changes while idle (so Randomize / other tabs stay in sync).
private struct SpreadsheetNumberField: View {
    let value: Double
    let isInt: Bool
    let commit: (Double) -> Void

    @State private var text = ""
    @State private var initialized = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .focused($focused)
            .onAppear { if !initialized { text = format(value); initialized = true } }
            .onChange(of: value) { _, newValue in if !focused { text = format(newValue) } }
            .onChange(of: focused) { _, isFocused in if !isFocused { commitText() } }
            .onSubmit { commitText() }
    }

    private func format(_ v: Double) -> String {
        isInt ? String(Int(v.rounded())) : v.formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
    }

    private func commitText() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if isInt, let i = Int(trimmed) {
            commit(Double(i))
            text = format(Double(i))
        } else if let d = Double(trimmed) {
            commit(d)
            text = format(d)
        } else {
            text = format(value) // reject unparseable input
        }
    }
}

private extension RegionCategory {
    /// The "Layer Type" column value.
    var spreadsheetTypeLabel: String {
        switch self {
        case .noise: "Noise"
        case .grid: "Grid"
        case .feature: "Features"
        case .cave: "Caves"
        }
    }

    /// Subtle per-section row background so the four families read apart in the flat list.
    var spreadsheetTint: Color {
        switch self {
        case .noise: Color.blue.opacity(0.10)
        case .grid: Color.green.opacity(0.10)
        case .feature: Color.orange.opacity(0.10)
        case .cave: Color.purple.opacity(0.10)
        }
    }
}
