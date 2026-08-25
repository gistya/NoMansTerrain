import NoMansTerrainCore
import SwiftUI

/// The "Spreadsheet" tab: a flat, spreadsheet-like grid of all 26 layers (rows) against a
/// customizable set of fields (columns). Every field of every layer model is available; the
/// visible columns are chosen with the ≡ button. Each visible field is two columns — its Min
/// and Max value. Cells for a field absent from a row's model are grayed out. Values here are
/// edited *without* the safe-range clamp — any Double / 64-bit Int is accepted, so you can
/// deliberately push a field past its documented bounds.
struct TerrainSpreadsheetView: View {
    @Bindable var session: TerrainEditorSession

    /// Visible field-column IDs, persisted as a comma-separated list.
    @AppStorage("terrainSpreadsheetColumns")
    private var visibleColumnsRaw = TerrainSpreadsheet.defaultVisibleColumnIDs.sorted().joined(separator: ",")

    @State private var showColumnPicker = false

    // Column widths.
    private let nameWidth: CGFloat = 132
    private let typeWidth: CGFloat = 86

    private var visibleIDs: Set<String> {
        Set(visibleColumnsRaw.split(separator: ",").map(String.init))
    }

    /// Columns to show, in registry order.
    private var visibleColumns: [SpreadsheetColumn] {
        TerrainSpreadsheet.columns.filter { visibleIDs.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            controls
            grid
        }
        .padding(.top, 8)
        .popover(isPresented: $showColumnPicker, arrowEdge: .top) {
            columnPicker
        }
    }

    private var controls: some View {
        HStack {
            Button {
                showColumnPicker = true
            } label: {
                Label("Columns", systemImage: "line.3.horizontal")
            }
            Text("Editing here ignores the safe range — any value is allowed.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal)
    }

    // MARK: - Grid

    private var grid: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                headerRow          // frozen vertically (sits above the vertical scroll)
                Divider()
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(TerrainSpreadsheet.rows) { row in
                            rowView(row)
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
            headerCell("Layer", width: nameWidth, align: .leading)
            headerCell("Layer Type", width: typeWidth, align: .leading)
            ForEach(visibleColumns) { col in
                headerCell("\(col.title) (Min)", width: width(col))
                headerCell("\(col.title) (Max)", width: width(col))
            }
        }
        .padding(.vertical, 4)
    }

    private func rowView(_ row: SpreadsheetRow) -> some View {
        HStack(spacing: 0) {
            Text(row.name)
                .font(.subheadline.weight(.medium))
                .frame(width: nameWidth, alignment: .leading)
            Text(row.section.spreadsheetTypeLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: typeWidth, alignment: .leading)
            ForEach(visibleColumns) { col in
                cell(col, row: row, limit: .min)
                cell(col, row: row, limit: .max)
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 2)
        .background(row.section.spreadsheetTint)
    }

    // MARK: - Cells

    private enum Limit { case min, max }

    private func binding(_ limit: Limit) -> Binding<TkVoxelGeneratorData> {
        limit == .min ? session.minDataBinding : session.maxDataBinding
    }

    @ViewBuilder
    private func cell(_ col: SpreadsheetColumn, row: SpreadsheetRow, limit: Limit) -> some View {
        let w = width(col)
        if let resolved = col.cell(for: row.base) {
            editor(resolved, limit: limit).frame(width: w).padding(.horizontal, 2)
        } else {
            // Field absent for this model → grayed, uneditable.
            Text("—")
                .font(.caption)
                .foregroundStyle(.quaternary)
                .frame(width: w, alignment: .center)
                .padding(.horizontal, 2)
        }
    }

    @ViewBuilder
    private func editor(_ cell: SpreadsheetCell, limit: Limit) -> some View {
        let data = binding(limit)
        switch cell {
        case .double(let kp):
            SpreadsheetNumberField(
                value: data.wrappedValue[keyPath: kp], isInt: false,
                commit: { data.wrappedValue[keyPath: kp] = $0 }
            )
        case .int(let kp):
            SpreadsheetNumberField(
                value: Double(data.wrappedValue[keyPath: kp]), isInt: true,
                commit: { data.wrappedValue[keyPath: kp] = Int($0.rounded()) }
            )
        case .bool(let kp):
            Toggle("", isOn: Binding(
                get: { data.wrappedValue[keyPath: kp] },
                set: { data.wrappedValue[keyPath: kp] = $0 }
            ))
            .labelsHidden()
        case .string(let kp):
            TextField("", text: Binding(
                get: { data.wrappedValue[keyPath: kp] },
                set: { data.wrappedValue[keyPath: kp] = $0 }
            ))
            .textFieldStyle(.roundedBorder)
        case .choice(let get, let set, let options):
            Picker("", selection: Binding(
                get: { get(data.wrappedValue) },
                set: { newValue in var d = data.wrappedValue; set(&d, newValue); data.wrappedValue = d }
            )) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
        }
    }

    private func width(_ col: SpreadsheetColumn) -> CGFloat {
        switch col.kind {
        case .bool: 56
        case .int: 84
        case .double: 92
        case .string: 150
        case .choice: 150
        }
    }

    private func headerCell(_ text: String, width: CGFloat, align: Alignment = .center) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(10)
            .frame(width: width, alignment: align)
            .padding(.horizontal, 2)
    }

    // MARK: - Column picker

    private var columnPicker: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Columns")
                .font(.headline)
                .padding([.horizontal, .top])
            Text("Show or hide each field's Min & Max columns.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal)
            Divider().padding(.vertical, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(TerrainSpreadsheet.groupOrder, id: \.self) { group in
                        let cols = TerrainSpreadsheet.columns.filter { $0.group == group }
                        if !cols.isEmpty {
                            Text(group).font(.subheadline.weight(.semibold))
                            ForEach(cols) { col in
                                let colToggle = Toggle(col.title, isOn: Binding(
                                    get: { visibleIDs.contains(col.id) },
                                    set: { setVisible(col.id, $0) }
                                ))
#if os(macOS)
                                colToggle.toggleStyle(.checkbox)
#else
                                colToggle
#endif
                            }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
        .frame(width: 320, height: 460)
    }

    private func setVisible(_ id: String, _ on: Bool) {
        var ids = visibleIDs
        if on { ids.insert(id) } else { ids.remove(id) }
        // Keep persisted order stable (registry order) so it round-trips predictably.
        visibleColumnsRaw = TerrainSpreadsheet.columns.map(\.id).filter { ids.contains($0) }.joined(separator: ",")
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
