import Foundation

// The data model behind a folder's "Compare All" sheet: 62 rows (the Min and Max file of each
// of the 31 slots) against a customizable set of columns. A column addresses ONE property of ONE
// layer — e.g. Grid ▸ Small ▸ IsActive — so it is exactly a (row, column) pair from
// `TerrainSpreadsheet`: the row picks the layer, the column picks the field. Read-only: this is
// for spotting where templates differ, not for editing.

/// One comparison column: a single field of a single layer.
public struct CompareColumn: Identifiable, Hashable, Sendable {
    /// A `TerrainSpreadsheet` row id — the layer, e.g. `"grid.small"`.
    public let layerID: String
    /// A `TerrainSpreadsheet` column id — the field, e.g. `"active"`.
    public let fieldID: String

    public var id: String { "\(layerID)|\(fieldID)" }

    public init(layerID: String, fieldID: String) {
        self.layerID = layerID
        self.fieldID = fieldID
    }

    /// Parses the persisted `"layer|field"` form.
    public init?(id: String) {
        let parts = id.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        self.init(layerID: String(parts[0]), fieldID: String(parts[1]))
    }
}

public enum TerrainCompare {
    /// Shown until the user adds their own: each template's Grid ▸ Small / Large ▸ IsActive.
    public static let defaultColumnIDs: [String] = ["grid.small|active", "grid.large|active"]

    // MARK: - Lookup

    public static func row(_ layerID: String) -> SpreadsheetRow? {
        TerrainSpreadsheet.rows.first { $0.id == layerID }
    }

    public static func field(_ fieldID: String) -> SpreadsheetColumn? {
        TerrainSpreadsheet.columns.first { $0.id == fieldID }
    }

    /// The concrete cell for a column, or nil when that field doesn't exist on that layer's model
    /// (e.g. a Turbulence field on a noise layer).
    public static func cell(for column: CompareColumn) -> SpreadsheetCell? {
        guard let row = row(column.layerID), let field = field(column.fieldID) else { return nil }
        return field.cell(for: row.base)
    }

    /// `true` when the column addresses a field that actually exists on that layer.
    public static func isValid(_ column: CompareColumn) -> Bool { cell(for: column) != nil }

    /// Column header, e.g. `"Small ▸ IsActive"`.
    public static func title(for column: CompareColumn) -> String {
        let layer = row(column.layerID)?.name ?? column.layerID
        let field = field(column.fieldID)?.title ?? column.fieldID
        return "\(layer) ▸ \(field)"
    }

    /// Longer form used in the editor's "Add to Compare" affordance and any error text.
    public static func qualifiedTitle(for column: CompareColumn) -> String {
        guard let row = row(column.layerID) else { return title(for: column) }
        let section = row.section.compareSectionName
        let field = field(column.fieldID)?.title ?? column.fieldID
        return "\(section) ▸ \(row.name) ▸ \(field)"
    }

    // MARK: - Values

    /// The displayed (and compared) value of a column in one terrain file.
    ///
    /// Rendering and comparison deliberately share one string so what you see is exactly what the
    /// "identical across all slots" test used.
    public static func value(of column: CompareColumn, in data: TkVoxelGeneratorData) -> String? {
        guard let cell = cell(for: column) else { return nil }
        return display(cell, in: data)
    }

    static func display(_ cell: SpreadsheetCell, in d: TkVoxelGeneratorData) -> String {
        switch cell {
        case .double(let kp): formatted(d[keyPath: kp])
        case .int(let kp): String(d[keyPath: kp])
        case .bool(let kp): d[keyPath: kp] ? "✅" : "❌"
        case .string(let kp): d[keyPath: kp]
        case .choice(let get, _, _): get(d)
        }
    }

    static func formatted(_ v: Double) -> String {
        v == v.rounded() && abs(v) < 1e15
            ? String(Int(v))
            : v.formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
    }

    // MARK: - Difference test

    /// One slot's pair of files.
    public struct SlotPair: Sendable {
        public let name: String
        public let min: TkVoxelGeneratorData
        public let max: TkVoxelGeneratorData

        public init(name: String, min: TkVoxelGeneratorData, max: TkVoxelGeneratorData) {
            self.name = name
            self.min = min
            self.max = max
        }
    }

    /// `true` when every slot holds the same value for this field — in which case comparing it
    /// tells you nothing, so the editor offers it as "Identical Across All Slots" instead.
    ///
    /// Min and Max are tested independently: a template's Min and Max are a *range* and normally
    /// differ from each other, so requiring all 62 files to match would call almost nothing
    /// identical. What matters is whether the slots differ *from each other*.
    public static func isIdenticalAcrossSlots(_ column: CompareColumn, _ slots: [SlotPair]) -> Bool {
        guard let cell = cell(for: column), slots.count > 1 else { return false }
        let firstMin = display(cell, in: slots[0].min)
        let firstMax = display(cell, in: slots[0].max)
        for slot in slots.dropFirst() {
            if display(cell, in: slot.min) != firstMin { return false }
            if display(cell, in: slot.max) != firstMax { return false }
        }
        return true
    }
}

extension RegionCategory {
    /// Section name as it reads in the compare column's qualified title.
    var compareSectionName: String {
        switch self {
        case .noise: "Noise"
        case .grid: "Grid"
        case .feature: "Features"
        case .cave: "Caves"
        }
    }
}
