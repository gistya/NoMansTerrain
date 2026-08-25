import Foundation

// The data model behind the single-terrain "Spreadsheet" tab: a flat list of the 26 layers
// (rows) and the exhaustive set of editable fields (columns). Columns are grouped by field
// NAME — a field present at the top level of several layer models is ONE shared column; a
// field unique to one model is its own column, absent (grayed) in the others. Nested fields
// (NoiseData, the Grid's Turbulence sub-layer, SuperFormula 1/2, SuperPrimitive) are surfaced
// as their own prefixed columns. Pure key-path data, no UI — the SwiftUI grid renders it.

/// Where a row's layer lives inside a `TkVoxelGeneratorData`, carrying its model type so a
/// column can offer the right leaf key path (or none, when the field is absent for that model).
public enum SpreadsheetRowBase: Sendable {
    case noise(WritableKeyPath<TkVoxelGeneratorData, TkNoiseUberLayerData>)
    case grid(WritableKeyPath<TkVoxelGeneratorData, TkNoiseGridData>)
    case feature(WritableKeyPath<TkVoxelGeneratorData, TkNoiseFeatureData>)
}

/// One editable cell resolved to a full key path (or get/set) into a `TkVoxelGeneratorData`.
public enum SpreadsheetCell: Sendable {
    case double(WritableKeyPath<TkVoxelGeneratorData, Double>)
    case int(WritableKeyPath<TkVoxelGeneratorData, Int>)
    case bool(WritableKeyPath<TkVoxelGeneratorData, Bool>)
    case string(WritableKeyPath<TkVoxelGeneratorData, String>)
    case choice(get: @Sendable (TkVoxelGeneratorData) -> String,
                set: @Sendable (inout TkVoxelGeneratorData, String) -> Void,
                options: [String])
}

/// One spreadsheet row = one game layer (Base…Continent, Small…Emeril, River…Substance, Mouth, Tunnel).
public struct SpreadsheetRow: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let section: RegionCategory
    public let base: SpreadsheetRowBase
}

/// The editor kind for a column's cells (drives width + which control the view renders).
public enum SpreadsheetValueKind: Sendable { case double, int, bool, string, choice }

/// One column = one field, addressed by name. `cell(for:)` returns the concrete cell for a
/// row's model, or nil when the field doesn't exist there (→ the cell is grayed, uneditable).
public struct SpreadsheetColumn: Identifiable, Sendable {
    public let id: String
    public let title: String
    /// Grouping shown in the ≡ customization popup (Common, Region, Noise Data, Grid, …).
    public let group: String
    public let kind: SpreadsheetValueKind
    let resolve: @Sendable (SpreadsheetRowBase) -> SpreadsheetCell?

    public func cell(for base: SpreadsheetRowBase) -> SpreadsheetCell? { resolve(base) }
}

public enum TerrainSpreadsheet {
    // MARK: - Rows (26 layers, in tab order)

    public static let rows: [SpreadsheetRow] = {
        var rows: [SpreadsheetRow] = []
        let noise: [(String, String, WritableKeyPath<TkVoxelGeneratorData, TkNoiseUberLayerData>)] = [
            ("noise.base", "Base", \.noiseLayers.base), ("noise.hill", "Hill", \.noiseLayers.hill),
            ("noise.mountain", "Mountain", \.noiseLayers.mountain), ("noise.rock", "Rock", \.noiseLayers.rock),
            ("noise.underWater", "Under Water", \.noiseLayers.underWater), ("noise.texture", "Texture", \.noiseLayers.texture),
            ("noise.elevation", "Elevation", \.noiseLayers.elevation), ("noise.continent", "Continent", \.noiseLayers.continent),
        ]
        rows += noise.map { SpreadsheetRow(id: $0.0, name: $0.1, section: .noise, base: .noise($0.2)) }

        let grid: [(String, String, WritableKeyPath<TkVoxelGeneratorData, TkNoiseGridData>)] = [
            ("grid.small", "Small", \.gridLayers.small), ("grid.large", "Large", \.gridLayers.large),
            ("grid.heridium", "Heridium", \.gridLayers.resourcesHeridium), ("grid.iridium", "Iridium", \.gridLayers.resourcesIridium),
            ("grid.copper", "Copper", \.gridLayers.resourcesCopper), ("grid.nickel", "Nickel", \.gridLayers.resourcesNickel),
            ("grid.aluminium", "Aluminium", \.gridLayers.resourcesAluminium), ("grid.gold", "Gold", \.gridLayers.resourcesGold),
            ("grid.emeril", "Emeril", \.gridLayers.resourcesEmeril),
        ]
        rows += grid.map { SpreadsheetRow(id: $0.0, name: $0.1, section: .grid, base: .grid($0.2)) }

        let features: [(String, String, WritableKeyPath<TkVoxelGeneratorData, TkNoiseFeatureData>)] = [
            ("feature.river", "River", \.features.river), ("feature.crater", "Crater", \.features.crater),
            ("feature.arches", "Arches", \.features.arches), ("feature.archesSmall", "Arches Small", \.features.archesSmall),
            ("feature.blobs", "Blobs", \.features.blobs), ("feature.blobsSmall", "Blobs Small", \.features.blobsSmall),
            ("feature.substance", "Substance", \.features.substance),
        ]
        rows += features.map { SpreadsheetRow(id: $0.0, name: $0.1, section: .feature, base: .feature($0.2)) }

        rows.append(SpreadsheetRow(id: "cave.mouth", name: "Mouth", section: .cave, base: .feature(\.caves.underground.mouth)))
        rows.append(SpreadsheetRow(id: "cave.tunnel", name: "Tunnel", section: .cave, base: .feature(\.caves.underground.tunnel)))
        return rows
    }()

    /// Shown by default (besides the always-present, read-only "Layer Type" column).
    public static let defaultVisibleColumnIDs: Set<String> = ["active", "turbActive"]

    // MARK: - Column factories

    private static func dCol(_ id: String, _ title: String, _ group: String,
                            noise: WritableKeyPath<TkNoiseUberLayerData, Double>? = nil,
                            grid: WritableKeyPath<TkNoiseGridData, Double>? = nil,
                            feature: WritableKeyPath<TkNoiseFeatureData, Double>? = nil) -> SpreadsheetColumn {
        SpreadsheetColumn(id: id, title: title, group: group, kind: .double) { base in
            switch base {
            case .noise(let b): return noise.map { .double(b.appending(path: $0)) }
            case .grid(let b): return grid.map { .double(b.appending(path: $0)) }
            case .feature(let b): return feature.map { .double(b.appending(path: $0)) }
            }
        }
    }

    private static func iCol(_ id: String, _ title: String, _ group: String,
                            noise: WritableKeyPath<TkNoiseUberLayerData, Int>? = nil,
                            grid: WritableKeyPath<TkNoiseGridData, Int>? = nil,
                            feature: WritableKeyPath<TkNoiseFeatureData, Int>? = nil) -> SpreadsheetColumn {
        SpreadsheetColumn(id: id, title: title, group: group, kind: .int) { base in
            switch base {
            case .noise(let b): return noise.map { .int(b.appending(path: $0)) }
            case .grid(let b): return grid.map { .int(b.appending(path: $0)) }
            case .feature(let b): return feature.map { .int(b.appending(path: $0)) }
            }
        }
    }

    private static func bCol(_ id: String, _ title: String, _ group: String,
                            noise: WritableKeyPath<TkNoiseUberLayerData, Bool>? = nil,
                            grid: WritableKeyPath<TkNoiseGridData, Bool>? = nil,
                            feature: WritableKeyPath<TkNoiseFeatureData, Bool>? = nil) -> SpreadsheetColumn {
        SpreadsheetColumn(id: id, title: title, group: group, kind: .bool) { base in
            switch base {
            case .noise(let b): return noise.map { .bool(b.appending(path: $0)) }
            case .grid(let b): return grid.map { .bool(b.appending(path: $0)) }
            case .feature(let b): return feature.map { .bool(b.appending(path: $0)) }
            }
        }
    }

    private static func sCol(_ id: String, _ title: String, _ group: String,
                            grid: WritableKeyPath<TkNoiseGridData, String>? = nil) -> SpreadsheetColumn {
        SpreadsheetColumn(id: id, title: title, group: group, kind: .string) { base in
            switch base {
            case .grid(let b): return grid.map { .string(b.appending(path: $0)) }
            default: return nil
            }
        }
    }

    private static func eCol<E: CaseIterable & RawRepresentable & Sendable>(
        _ id: String, _ title: String, _ group: String,
        noise: WritableKeyPath<TkNoiseUberLayerData, E>? = nil,
        grid: WritableKeyPath<TkNoiseGridData, E>? = nil,
        feature: WritableKeyPath<TkNoiseFeatureData, E>? = nil
    ) -> SpreadsheetColumn where E.RawValue == String {
        let options = E.allCases.map(\.rawValue)
        func choice(_ kp: WritableKeyPath<TkVoxelGeneratorData, E>) -> SpreadsheetCell {
            .choice(
                get: { $0[keyPath: kp].rawValue },
                set: { d, v in if let e = E(rawValue: v) { d[keyPath: kp] = e } },
                options: options
            )
        }
        return SpreadsheetColumn(id: id, title: title, group: group, kind: .choice) { base in
            switch base {
            case .noise(let b): return noise.map { choice(b.appending(path: $0)) }
            case .grid(let b): return grid.map { choice(b.appending(path: $0)) }
            case .feature(let b): return feature.map { choice(b.appending(path: $0)) }
            }
        }
    }

    // MARK: - Columns (exhaustive; grouped by field name)

    public static let columns: [SpreadsheetColumn] = [
        // ---- Common (present at the top level of several models) ----
        bCol("active", "IsActive", "Common", noise: \.active, grid: \.active, feature: \.active),
        iCol("maximumLOD", "Maximum LOD", "Common", noise: \.maximumLOD, grid: \.maximumLOD, feature: \.maximumLOD),
        bCol("subtract", "Subtract", "Common", noise: \.subtract, grid: \.subtract, feature: \.subtract),
        eCol("voxelType", "Voxel Type", "Common", noise: \.voxelType.noiseVoxelType, grid: \.voxelType.noiseVoxelType, feature: \.voxelType.noiseVoxelType),
        eCol("offset", "Offset", "Common", noise: \.offset.offsetType, grid: \.offset.offsetType, feature: \.offset.offsetType),
        dCol("heightOffset", "Height Offset", "Common", noise: \.heightOffset, grid: \.heightOffset, feature: \.heightOffset),
        iCol("seedOffset", "Seed Offset", "Common", noise: \.seedOffset, grid: \.seedOffset, feature: \.seedOffset),
        dCol("tileBlendMeters", "Tile Blend Meters", "Common", noise: \.tileBlendMeters, grid: \.tileBlendMeters, feature: \.tileBlendMeters),
        dCol("smoothRadius", "Smooth Radius", "Common", noise: \.smoothRadius, grid: \.smoothRadius, feature: \.smoothRadius),
        dCol("width", "Width", "Common", noise: \.width, feature: \.width),
        dCol("height", "Height", "Common", noise: \.height, feature: \.height),
        iCol("octaves", "Octaves", "Common", noise: \.noiseData.octaves, feature: \.octaves),

        // ---- Region ----
        dCol("regionRatio", "Region Ratio", "Region", noise: \.regionRatio, grid: \.regionRatio),
        dCol("regionScale", "Region Scale", "Region", noise: \.regionScale, grid: \.regionScale),
        dCol("regionGain", "Region Gain", "Region", noise: \.regionGain),
        dCol("ratio", "Ratio", "Region", feature: \.ratio),
        dCol("regionSize", "Region Size", "Region", feature: \.regionSize),

        // ---- Noise Data (noise layers only) ----
        dCol("slopeGain", "Slope Gain", "Noise Data", noise: \.noiseData.slopeGain),
        dCol("slopeBias", "Slope Bias", "Noise Data", noise: \.noiseData.slopeBias),
        dCol("sharpToRound", "Sharp To Round", "Noise Data", noise: \.noiseData.sharpToRoundFeatures),
        dCol("amplifyFeatures", "Amplify Features", "Noise Data", noise: \.noiseData.amplifyFeatures),
        dCol("perturbFeatures", "Perturb Features", "Noise Data", noise: \.noiseData.perturbFeatures),
        dCol("altitudeErosion", "Altitude Erosion", "Noise Data", noise: \.noiseData.altitudeErosion),
        dCol("ridgeErosion", "Ridge Erosion", "Noise Data", noise: \.noiseData.ridgeErosion),
        dCol("slopeErosion", "Slope Erosion", "Noise Data", noise: \.noiseData.slopeErosion),
        dCol("lacunarity", "Lacunarity", "Noise Data", noise: \.noiseData.lacunarity),
        dCol("gain", "Gain", "Noise Data", noise: \.noiseData.gain),
        dCol("remapFromMin", "Remap From Min", "Noise Data", noise: \.noiseData.remapFromMin),
        dCol("remapFromMax", "Remap From Max", "Noise Data", noise: \.noiseData.remapFromMax),
        dCol("remapToMin", "Remap To Min", "Noise Data", noise: \.noiseData.remapToMin),
        dCol("remapToMax", "Remap To Max", "Noise Data", noise: \.noiseData.remapToMax),
        eCol("debugNoiseType", "Debug Noise Type", "Noise Data", noise: \.noiseData.debugNoiseType),

        // ---- Plateau / Water (noise layers only) ----
        dCol("plateauStratas", "Plateau Stratas", "Plateau", noise: \.plateauStratas),
        iCol("plateauSharpness", "Plateau Sharpness", "Plateau", noise: \.plateauSharpness),
        dCol("plateauRegionSize", "Plateau Region Size", "Plateau", noise: \.plateauRegionSize),
        eCol("waterFade", "Water Fade", "Plateau", noise: \.waterFade),

        // ---- Grid (grid layers only) ----
        bCol("swapZY", "Swap ZY", "Grid", grid: \.swapZY),
        bCol("hemisphere", "Hemisphere", "Grid", grid: \.hemisphere),
        eCol("noiseGridType", "Noise Grid Type", "Grid", grid: \.noiseGridType),
        sCol("filename", "Filename", "Grid", grid: \.filename),
        dCol("minWidth", "Min Width", "Grid", grid: \.minWidth),
        dCol("maxWidth", "Max Width", "Grid", grid: \.maxWidth),
        dCol("minHeight", "Min Height", "Grid", grid: \.minHeight),
        dCol("maxHeight", "Max Height", "Grid", grid: \.maxHeight),
        dCol("minHeightOffset", "Min Height Offset", "Grid", grid: \.minHeightOffset),
        dCol("maxHeightOffset", "Max Height Offset", "Grid", grid: \.maxHeightOffset),
        dCol("yaw", "Yaw", "Grid", grid: \.yaw),
        dCol("pitch", "Pitch", "Grid", grid: \.pitch),
        dCol("roll", "Roll", "Grid", grid: \.roll),
        dCol("varyYaw", "Vary Yaw", "Grid", grid: \.varyYaw),
        dCol("varyPitch", "Vary Pitch", "Grid", grid: \.varyPitch),
        dCol("varyRoll", "Vary Roll", "Grid", grid: \.varyRoll),
        dCol("randomPrimitive", "Random Primitive", "Grid", grid: \.randomPrimitive),

        // ---- Turbulence sub-layer (grid layers only) ----
        bCol("turbActive", "Turbulence IsActive", "Turbulence", grid: \.turbulenceNoiseLayer.active),
        iCol("turbMaximumLOD", "Turbulence Maximum LOD", "Turbulence", grid: \.turbulenceNoiseLayer.maximumLOD),
        bCol("turbSubtract", "Turbulence Subtract", "Turbulence", grid: \.turbulenceNoiseLayer.subtract),
        eCol("turbVoxelType", "Turbulence Voxel Type", "Turbulence", grid: \.turbulenceNoiseLayer.voxelType.noiseVoxelType),
        dCol("turbHeight", "Turbulence Height", "Turbulence", grid: \.turbulenceNoiseLayer.height),
        dCol("turbWidth", "Turbulence Width", "Turbulence", grid: \.turbulenceNoiseLayer.width),
        dCol("turbRegionRatio", "Turbulence Region Ratio", "Turbulence", grid: \.turbulenceNoiseLayer.regionRatio),
        dCol("turbRegionScale", "Turbulence Region Scale", "Turbulence", grid: \.turbulenceNoiseLayer.regionScale),
        dCol("turbRegionGain", "Turbulence Region Gain", "Turbulence", grid: \.turbulenceNoiseLayer.regionGain),
        dCol("turbSmoothRadius", "Turbulence Smooth Radius", "Turbulence", grid: \.turbulenceNoiseLayer.smoothRadius),
        dCol("turbHeightOffset", "Turbulence Height Offset", "Turbulence", grid: \.turbulenceNoiseLayer.heightOffset),
        eCol("turbOffset", "Turbulence Offset", "Turbulence", grid: \.turbulenceNoiseLayer.offset.offsetType),
        eCol("turbWaterFade", "Turbulence Water Fade", "Turbulence", grid: \.turbulenceNoiseLayer.waterFade),
        dCol("turbPlateauStratas", "Turbulence Plateau Stratas", "Turbulence", grid: \.turbulenceNoiseLayer.plateauStratas),
        iCol("turbPlateauSharpness", "Turbulence Plateau Sharpness", "Turbulence", grid: \.turbulenceNoiseLayer.plateauSharpness),
        dCol("turbPlateauRegionSize", "Turbulence Plateau Region Size", "Turbulence", grid: \.turbulenceNoiseLayer.plateauRegionSize),
        iCol("turbSeedOffset", "Turbulence Seed Offset", "Turbulence", grid: \.turbulenceNoiseLayer.seedOffset),
        dCol("turbTileBlendMeters", "Turbulence Tile Blend Meters", "Turbulence", grid: \.turbulenceNoiseLayer.tileBlendMeters),
        iCol("turbOctaves", "Turbulence Octaves", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.octaves),
        dCol("turbSlopeGain", "Turbulence Slope Gain", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.slopeGain),
        dCol("turbSlopeBias", "Turbulence Slope Bias", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.slopeBias),
        dCol("turbSharpToRound", "Turbulence Sharp To Round", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.sharpToRoundFeatures),
        dCol("turbAmplifyFeatures", "Turbulence Amplify Features", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.amplifyFeatures),
        dCol("turbPerturbFeatures", "Turbulence Perturb Features", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.perturbFeatures),
        dCol("turbAltitudeErosion", "Turbulence Altitude Erosion", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.altitudeErosion),
        dCol("turbRidgeErosion", "Turbulence Ridge Erosion", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.ridgeErosion),
        dCol("turbSlopeErosion", "Turbulence Slope Erosion", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.slopeErosion),
        dCol("turbLacunarity", "Turbulence Lacunarity", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.lacunarity),
        dCol("turbGain", "Turbulence Gain", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.gain),
        dCol("turbRemapFromMin", "Turbulence Remap From Min", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.remapFromMin),
        dCol("turbRemapFromMax", "Turbulence Remap From Max", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.remapFromMax),
        dCol("turbRemapToMin", "Turbulence Remap To Min", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.remapToMin),
        dCol("turbRemapToMax", "Turbulence Remap To Max", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.remapToMax),
        eCol("turbDebugNoiseType", "Turbulence Debug Noise Type", "Turbulence", grid: \.turbulenceNoiseLayer.noiseData.debugNoiseType),

        // ---- SuperFormula 1 / 2 (grid layers only) ----
        dCol("sf1FormM", "SuperFormula 1 Form M", "SuperFormula 1", grid: \.superFormula1.formM),
        dCol("sf1FormN1", "SuperFormula 1 Form N1", "SuperFormula 1", grid: \.superFormula1.formN1),
        dCol("sf1FormN2", "SuperFormula 1 Form N2", "SuperFormula 1", grid: \.superFormula1.formN2),
        dCol("sf1FormN3", "SuperFormula 1 Form N3", "SuperFormula 1", grid: \.superFormula1.formN3),
        dCol("sf2FormM", "SuperFormula 2 Form M", "SuperFormula 2", grid: \.superFormula2.formM),
        dCol("sf2FormN1", "SuperFormula 2 Form N1", "SuperFormula 2", grid: \.superFormula2.formN1),
        dCol("sf2FormN2", "SuperFormula 2 Form N2", "SuperFormula 2", grid: \.superFormula2.formN2),
        dCol("sf2FormN3", "SuperFormula 2 Form N3", "SuperFormula 2", grid: \.superFormula2.formN3),

        // ---- SuperPrimitive (grid layers only) ----
        dCol("spWidth", "SuperPrimitive Width", "SuperPrimitive", grid: \.superPrimitive.width),
        dCol("spHeight", "SuperPrimitive Height", "SuperPrimitive", grid: \.superPrimitive.height),
        dCol("spDepth", "SuperPrimitive Depth", "SuperPrimitive", grid: \.superPrimitive.depth),
        dCol("spThickness", "SuperPrimitive Thickness", "SuperPrimitive", grid: \.superPrimitive.thickness),
        dCol("spCornerRadiusXY", "SuperPrimitive Corner Radius XY", "SuperPrimitive", grid: \.superPrimitive.cornerRadiusXY),
        dCol("spCornerRadiusZ", "SuperPrimitive Corner Radius Z", "SuperPrimitive", grid: \.superPrimitive.cornerRadiusZ),
        dCol("spBottomRadiusOffset", "SuperPrimitive Bottom Radius Offset", "SuperPrimitive", grid: \.superPrimitive.bottomRadiusOffset),

        // ---- Features / Caves only ----
        bCol("trench", "Trench", "Feature", feature: \.trench),
        eCol("featureType", "Feature Type", "Feature", feature: \.featureType),
        dCol("heightVarianceAmplitude", "Height Variance Amplitude", "Feature", feature: \.heightVarianceAmplitude),
        dCol("heightVarianceFrequency", "Height Variance Frequency", "Feature", feature: \.heightVarianceFrequency),
    ]

    /// Column groups in display order (for the ≡ popup).
    public static let groupOrder: [String] = [
        "Common", "Region", "Noise Data", "Plateau", "Grid", "Turbulence",
        "SuperFormula 1", "SuperFormula 2", "SuperPrimitive", "Feature",
    ]
}
