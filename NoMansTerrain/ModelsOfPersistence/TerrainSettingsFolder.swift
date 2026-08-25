import NoMansTerrainCore
import Foundation
import SwiftData

/// A staging area for assembling a full custom terrain set: one slot per game terrain
/// position (31 of them), each filled by linking a library terrain, copying a snapshot,
/// or auto-filling. Exported as a single `voxelgeneratorsettings.MXML`.
@Model
final class TerrainSettingsFolder {
    var name: String

    @Relationship(deleteRule: .cascade, inverse: \TerrainSlot.folder)
    var slots: [TerrainSlot] = []

    init(name: String) {
        self.name = name
    }

    /// Slots in game order (the relationship itself is unordered).
    var orderedSlots: [TerrainSlot] {
        slots.sorted { $0.presetOrder < $1.presetOrder }
    }

    var filledCount: Int { slots.lazy.filter(\.isFilled).count }

    var allFilled: Bool {
        slots.count == TerrainPreset.all.count && slots.allSatisfy(\.isFilled)
    }
}

/// One position in a ``TerrainSettingsFolder``: either empty, or a **reference** to the
/// one terrain that occupies it.
///
/// The slot stores no terrain data of its own. It owns a private `TerrainSetting` — never
/// the sidebar's object — so a folder copy and a library copy edit independently, and a
/// view can bind to that single terrain instead of to the whole 31-slot folder. The older
/// design inlined the entire terrain as a JSON blob per slot, which meant every autosave
/// re-encoded ~8KB twice and invalidated the folder (and therefore every other slot).
@Model
final class TerrainSlot {
    /// 0–30, matching `TerrainPreset.all` (which is sorted by game order).
    var presetOrder: Int

    /// The terrain occupying this slot. Cascade-deleted with the slot, because the folder
    /// owns it outright.
    @Relationship(deleteRule: .cascade, inverse: \TerrainSetting.owningSlot)
    var terrain: TerrainSetting?

    var folder: TerrainSettingsFolder?

    // MARK: Legacy storage
    // Retained ONLY so pre-reference stores migrate without data loss (see
    // `migrateLegacyStorageIfNeeded`). Nothing writes these any more.
    var linkedTerrain: TerrainSetting?
    var snapshotMinData: Data?
    var snapshotMaxData: Data?
    var label: String?

    init(presetOrder: Int) {
        self.presetOrder = presetOrder
    }

    var preset: TerrainPreset? {
        let all = TerrainPreset.all
        return all.indices.contains(presetOrder) ? all[presetOrder] : nil
    }

    var isFilled: Bool { terrain != nil }

    var resolvedMin: TkVoxelGeneratorData? { terrain?.sendableMin }
    var resolvedMax: TkVoxelGeneratorData? { terrain?.sendableMax }

    var displayLabel: String { terrain?.name ?? "Empty" }

    // MARK: - Mutation

    /// Put an existing terrain object into this slot, transferring ownership to the folder.
    /// Use for "Move"; for "Copy" hand in a fresh copy.
    func adopt(_ newTerrain: TerrainSetting) {
        terrain = newTerrain
        clearLegacyStorage()
    }

    /// Fill (or overwrite) this slot's terrain with the given Min/Max pair.
    ///
    /// Updating in place matters: it reuses the existing `TerrainSetting` row so the
    /// per-section granular write path applies, rather than replacing the object.
    func setSnapshot(min: TkVoxelGeneratorData, max: TkVoxelGeneratorData, label: String) {
        if let terrain {
            terrain.name = label
            terrain.replaceAllSections(min: min, max: max)
        } else {
            terrain = TerrainSetting(
                name: label,
                preset: preset ?? TerrainPreset(kind: .floatingIslands, category: .standard),
                min: TerrainMin(min: min),
                max: TerrainMax(max: max),
                isCustom: true
            )
        }
        clearLegacyStorage()
    }

    func clear() {
        terrain = nil          // cascade-deletes the owned terrain
        clearLegacyStorage()
    }

    // MARK: - Migration

    /// Converts a pre-reference slot (inline JSON snapshot, or a live link to a library
    /// terrain) into an owned terrain reference. Idempotent, so it is safe to run on every
    /// launch.
    func migrateLegacyStorageIfNeeded() {
        guard terrain == nil else { clearLegacyStorage(); return }
        if let mn = Self.decode(snapshotMinData), let mx = Self.decode(snapshotMaxData) {
            setSnapshot(min: mn, max: mx, label: label ?? preset?.displayName ?? "Slot")
        } else if let linked = linkedTerrain {
            // A live link becomes an independent copy — the folder owns its terrains.
            setSnapshot(min: linked.sendableMin, max: linked.sendableMax, label: linked.name)
        }
    }

    private func clearLegacyStorage() {
        if linkedTerrain != nil { linkedTerrain = nil }
        if snapshotMinData != nil { snapshotMinData = nil }
        if snapshotMaxData != nil { snapshotMaxData = nil }
        if label != nil { label = nil }
    }

    private static func decode(_ data: Data?) -> TkVoxelGeneratorData? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(TkVoxelGeneratorData.self, from: data)
    }
}
