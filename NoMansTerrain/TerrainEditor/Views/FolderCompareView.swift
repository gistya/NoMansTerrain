import AppKit
import NoMansTerrainCore
import SwiftUI

/// A folder's "Compare All" sheet: every slot's Min and Max file as rows (62 when the folder is
/// full), against the fields picked with "Add to Compare" in the terrain editor.
///
/// Read-only by design — this is for seeing where templates diverge, not for editing. Columns are
/// added and removed from the editor's field rows, so there is no picker sidebar here.
///
/// Built from two `Table`s: the slot identity on the left and the values on the right, with their
/// scroll positions locked together so the left pane reads as a frozen column. `Table` has no
/// column-pinning API, and SwiftUI's scroll modifiers do not reach it (it is NSTableView-backed),
/// so the lock is made in AppKit by `FrozenColumnSync`.
struct FolderCompareView: View {
    let folder: TerrainSettingsFolder
    let store: CompareColumnStore
    /// Returns to the folder grid.
    let onBack: () -> Void
    /// Double-clicking a cell opens that slot's terrain at the section and tab holding the field.
    /// `column` is nil when the slot's name was double-clicked, meaning "just open it".
    let onOpen: (Int, CompareColumn?) -> Void

    /// Decoded once when the view appears — never per render. Each slot's terrain has to be
    /// assembled from its per-section columns, which is far too costly to repeat while scrolling.
    @State private var rows: [CompareRow] = []
    @State private var isLoading = true
    /// Shared by both tables, so clicking either one's header sorts the whole sheet.
    @State private var sort: [CompareRowSort] = []

    private let frozenPaneWidth: CGFloat = 290

    private var columns: [CompareColumn] { store.columns }

    private var sortedRows: [CompareRow] {
        sort.isEmpty ? rows : rows.sorted(using: sort)
    }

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

    private var grid: some View {
        HStack(spacing: 0) {
            frozenTable
                .frame(width: frozenPaneWidth)
            Divider()
            valueTable
        }
        .background(FrozenColumnSync())
    }

    private var frozenTable: some View {
        Table(sortedRows, sortOrder: $sort) {
            TableColumn(Text("Slot"), sortUsing: CompareRowSort(key: .slot)) { row in
                cell(row) {
                    Text(row.slotName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                }
            }
            .width(min: 140, ideal: 200)

            TableColumn(Text("File"), sortUsing: CompareRowSort(key: .limit)) { row in
                cell(row) {
                    Text(row.limit)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 44, ideal: 54)
        }
        .alternatingRowBackgrounds(.disabled)
    }

    private var valueTable: some View {
        Table(sortedRows, sortOrder: $sort) {
            TableColumnForEach(columns) { column in
                TableColumn(
                    Text(TerrainCompare.title(for: column)),
                    sortUsing: CompareRowSort(key: .field(column))
                ) { row in
                    let value = TerrainCompare.value(of: column, in: row.data)
                    cell(row, alignment: .trailing, column: column) {
                        Text(value ?? "—")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(value == nil ? .quaternary : .primary)
                            .lineLimit(1)
                    }
                }
                .width(min: 80, ideal: 130)
            }
        }
        .alternatingRowBackgrounds(.disabled)
    }

    /// Wraps a cell's content so the category tint fills the cell edge to edge — a `Table` has no
    /// row-background API, so the row colour is painted by every cell agreeing on it.
    ///
    /// Also carries the double-click. `Table`'s own selection is row-level, which cannot say
    /// *which field* was clicked, so the gesture lives on the cell.
    private func cell(
        _ row: CompareRow,
        alignment: Alignment = .leading,
        column: CompareColumn? = nil,
        @ViewBuilder content: () -> some View
    ) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .padding(.horizontal, 4)
            .background(rowBackgroundColor(isOffset: row.isOffset, category: row.category))
            .contentShape(.rect)
            .onTapGesture(count: 2) { onOpen(row.slotOrder, column) }
            .help(column.map {
                "Double-click to edit \(TerrainCompare.qualifiedTitle(for: $0)) in \(row.slotName)"
            } ?? "Double-click to open \(row.slotName)")
    }

    private func rowBackgroundColor(isOffset: Bool, category: CompareRow.Category) -> Color {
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

    // MARK: - Loading

    private func load() async {
        guard rows.isEmpty else { return }
        var built: [CompareRow] = []
        var isOffset = false
        for slot in folder.orderedSlots {
            guard let terrain = slot.terrain else { continue }
            isOffset.toggle()
            let name = "\(slot.preset?.displayName ?? "Slot \(slot.presetOrder + 1)") — \(terrain.name)"
            built.append(CompareRow(id: "\(slot.presetOrder)-min", slotOrder: slot.presetOrder, slotName: name,
                                    limit: "Min", data: terrain.sendableMin, isMin: true, isOffset: isOffset))
            built.append(CompareRow(id: "\(slot.presetOrder)-max", slotOrder: slot.presetOrder, slotName: name,
                                    limit: "Max", data: terrain.sendableMax, isMin: false, isOffset: isOffset))
        }
        rows = built
        isLoading = false
    }
}

// MARK: - Frozen column

/// Locks the two `Table`s' vertical scrolling together, which is what makes the left pane read as
/// a frozen column.
///
/// This has to be done in AppKit: `Table` is NSTableView-backed and ignores `scrollPosition` and
/// `onScrollGeometryChange` entirely (measured — neither ever fires on a `Table`).
///
/// The two scroll views are found by walking *up* from this marker to the lowest ancestor holding
/// at least two of them. Searching the whole window would also catch the sidebar's `List`, which
/// is an NSTableView too, and lock the sheet to the sidebar.
private struct FrozenColumnSync: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ view: NSView, context: Context) {
        // One turn later: on this pass the tables are not in the hierarchy yet.
        DispatchQueue.main.async { context.coordinator.link(from: view) }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.unlink()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var observers: [NSObjectProtocol] = []
        private weak var linkedTo: NSScrollView?
        /// Guards the echo: mirroring A onto B moves B, which would otherwise mirror back.
        private var isMirroring = false

        func link(from marker: NSView) {
            let pair = Self.scopedPair(from: marker)
            guard pair.count >= 2 else { return }
            let (left, right) = (pair[0], pair[1])
            guard linkedTo !== right else { return }
            unlink()
            linkedTo = right
            observe(left, mirroringTo: right)
            observe(right, mirroringTo: left)
        }

        func unlink() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            linkedTo = nil
        }

        private func observe(_ source: NSScrollView, mirroringTo target: NSScrollView) {
            source.contentView.postsBoundsChangedNotifications = true
            let token = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: source.contentView,
                queue: .main
            ) { [weak self, weak source, weak target] _ in
                guard let self, let source, let target, !self.isMirroring else { return }
                let y = source.contentView.bounds.origin.y
                guard abs(target.contentView.bounds.origin.y - y) > 0.5 else { return }
                self.isMirroring = true
                target.contentView.scroll(to: NSPoint(x: target.contentView.bounds.origin.x, y: y))
                target.reflectScrolledClipView(target.contentView)
                self.isMirroring = false
            }
            observers.append(token)
        }

        /// The lowest ancestor of `marker` containing at least two table-backed scroll views.
        private static func scopedPair(from marker: NSView) -> [NSScrollView] {
            var node: NSView? = marker
            while let current = node {
                var found: [NSScrollView] = []
                collect(current, into: &found)
                if found.count >= 2 { return found }
                node = current.superview
            }
            return []
        }

        private static func collect(_ view: NSView, into out: inout [NSScrollView]) {
            if let scroll = view as? NSScrollView, scroll.documentView is NSTableView {
                out.append(scroll)
            }
            for sub in view.subviews { collect(sub, into: &out) }
        }
    }
}
