import Foundation

/// One rendered line: a slot's Min or Max file.
public struct CompareRow: Identifiable, Sendable {
    public let id: String
    public let slotOrder: Int
    public let slotName: String
    public let limit: String
    public let data: TkVoxelGeneratorData
    public let isMin: Bool
    public let isOffset: Bool

    public var category: Category {
        if slotName.contains("Purple") { .purple }
        else if slotName.contains("Prime") { .prime }
        else { .original }
    }

    public enum Category: Sendable {
        case purple
        case prime
        case original
    }

    public init(id: String, slotOrder: Int, slotName: String, limit: String,
                data: TkVoxelGeneratorData, isMin: Bool, isOffset: Bool) {
        self.id = id
        self.slotOrder = slotOrder
        self.slotName = slotName
        self.limit = limit
        self.data = data
        self.isMin = isMin
        self.isOffset = isOffset
    }
}

/// Sorts compare rows by any column. `Table`'s built-in `value:` sorting needs a key path, which
/// a runtime-chosen field has no way to supply, so sorting goes through this instead.
///
/// Values are compared numerically whenever both parse as numbers — otherwise `"10"` would sort
/// before `"9"`, which is exactly wrong for a sheet full of thresholds and scales.
public struct CompareRowSort: SortComparator {
    public enum Key: Hashable, Sendable {
        case slot
        case limit
        case field(CompareColumn)
    }

    public let key: Key
    public var order: SortOrder = .forward

    public init(key: Key, order: SortOrder = .forward) {
        self.key = key
        self.order = order
    }

    public func compare(_ lhs: CompareRow, _ rhs: CompareRow) -> ComparisonResult {
        let result = rank(lhs, rhs)
        return order == .forward ? result : result.reversed
    }

    private func rank(_ lhs: CompareRow, _ rhs: CompareRow) -> ComparisonResult {
        switch key {
        case .slot:
            // Keep each slot's Min and Max together and in that order.
            let byName = lhs.slotName.localizedStandardCompare(rhs.slotName)
            return byName == .orderedSame ? limitOrder(lhs, rhs) : byName
        case .limit:
            let byLimit = limitOrder(lhs, rhs)
            return byLimit == .orderedSame
                ? lhs.slotName.localizedStandardCompare(rhs.slotName)
                : byLimit
        case .field(let column):
            let a = TerrainCompare.value(of: column, in: lhs.data)
            let b = TerrainCompare.value(of: column, in: rhs.data)
            let byValue = compareValues(a, b)
            // Ties fall back to slot order so the sheet never reshuffles arbitrarily.
            guard byValue == .orderedSame else { return byValue }
            let byName = lhs.slotName.localizedStandardCompare(rhs.slotName)
            return byName == .orderedSame ? limitOrder(lhs, rhs) : byName
        }
    }

    private func limitOrder(_ lhs: CompareRow, _ rhs: CompareRow) -> ComparisonResult {
        lhs.isMin == rhs.isMin ? .orderedSame : (lhs.isMin ? .orderedAscending : .orderedDescending)
    }

    private func compareValues(_ a: String?, _ b: String?) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        case (let a?, let b?):
            if let x = Double(a), let y = Double(b) {
                return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
            }
            return a.localizedStandardCompare(b)
        }
    }
}

private extension ComparisonResult {
    var reversed: ComparisonResult {
        switch self {
        case .orderedAscending: .orderedDescending
        case .orderedDescending: .orderedAscending
        case .orderedSame: .orderedSame
        }
    }
}

