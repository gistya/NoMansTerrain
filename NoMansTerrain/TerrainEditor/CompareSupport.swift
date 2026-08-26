import NoMansTerrainCore
import SwiftUI

/// The set of fields the folder's "Compare All" sheet shows. Persisted globally (like the
/// single-terrain spreadsheet's column choice) so a chosen comparison sticks between folders.
@MainActor
@Observable
final class CompareColumnStore {
    private static let storageKey = "terrainCompareColumns"

    private(set) var columns: [CompareColumn] = []

    init() {
        let raw = UserDefaults.standard.string(forKey: Self.storageKey)
        let ids = raw.map { $0.isEmpty ? [] : $0.split(separator: ",").map(String.init) }
            ?? TerrainCompare.defaultColumnIDs
        columns = ids.compactMap(CompareColumn.init(id:)).filter(TerrainCompare.isValid)
    }

    func contains(_ column: CompareColumn) -> Bool { columns.contains(column) }

    func setIncluded(_ column: CompareColumn, _ included: Bool) {
        guard TerrainCompare.isValid(column) else { return }
        if included {
            guard !columns.contains(column) else { return }
            columns.append(column)
        } else {
            columns.removeAll { $0 == column }
        }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(columns.map(\.id).joined(separator: ","), forKey: Self.storageKey)
    }
}

/// Everything a field in the editor needs to offer "Add to Compare": the folder's slot contents
/// (to decide whether a field actually differs anywhere) and the chosen-column store.
///
/// Present only when editing a terrain that lives in a folder — a sidebar terrain has nothing to
/// compare against, so no checkbox appears there.
@MainActor
@Observable
final class FolderCompareContext {
    let store: CompareColumnStore
    /// Every slot's Min/Max pair, decoded **once** when the editor opens.
    private let slots: [TerrainCompare.SlotPair]
    /// Memoised per column — the identical-across-slots test walks all 31 slots, far too much to
    /// repeat for every field on every render pass.
    private var identicalCache: [CompareColumn: Bool] = [:]

    init(slots: [TerrainCompare.SlotPair], store: CompareColumnStore) {
        self.slots = slots
        self.store = store
    }

    /// `true` when no slot differs from any other in this field, so comparing it is pointless.
    func isIdenticalAcrossSlots(_ column: CompareColumn) -> Bool {
        if let cached = identicalCache[column] { return cached }
        let result = TerrainCompare.isIdenticalAcrossSlots(column, slots)
        identicalCache[column] = result
        return result
    }
}

/// The layer currently being edited, so a field can name itself as `layer × field`.
///
/// `prefix` exists because the grid editor renders its Turbulence sub-layer with the *same*
/// `UberLayerEditorContent` used for noise layers: inside it, field `active` means the registry's
/// `turbActive`. Setting the prefix once at the nesting point keeps every field call site free of
/// that distinction.
struct CompareScope: Equatable {
    var layerID: String
    var prefix: String = ""

    func column(for fieldID: String) -> CompareColumn {
        let resolved = prefix.isEmpty
            ? fieldID
            : prefix + fieldID.prefix(1).uppercased() + String(fieldID.dropFirst())
        return CompareColumn(layerID: layerID, fieldID: resolved)
    }
}

extension EnvironmentValues {
    @Entry var compareScope: CompareScope?
    @Entry var folderCompare: FolderCompareContext?
}

/// The "Add to Compare" affordance shown beside a field's label in the editor.
///
/// Renders nothing unless we're editing inside a folder AND the field resolves to a real column.
/// A field every slot agrees on is shown as inert text instead of a checkbox — you can only
/// compare things that actually differ somewhere.
struct AddToCompareToggle: View {
    let fieldID: String

    @Environment(\.compareScope) private var scope
    @Environment(\.folderCompare) private var context

    var body: some View {
        if let scope, let context {
            let column = scope.column(for: fieldID)
            let isOn = Binding(
                get: { context.store.contains(column) },
                set: { context.store.setIncluded(column, $0) }
            )
            
            if TerrainCompare.isValid(column) {
                if context.isIdenticalAcrossSlots(column) {
                    Text("Identical Across All Slots")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Every slot in this folder holds the same value, so there is nothing to compare.")
                } else {
                    HStack(spacing: 8) {
                        Text("Add to Compare")
                            .font(.caption)
                            .bold()
                            .foregroundStyle(.secondary)
                        Toggle("", isOn: isOn)
                        .labelsHidden()
                    }
                    .fixedSize()
                    .padding(4)
                    .background(isOn.wrappedValue ? Color(.green).opacity(0.4) : Color(.black).opacity(0.2))
                    .cornerRadius(6)
                    .help("Show \(TerrainCompare.qualifiedTitle(for: column)) as a column in Compare All")
                }
            }
        }
    }
}
