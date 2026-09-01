import NoMansTerrainCore
//
//  Nah_Bruh_s_TerrainTests.swift
//  Nah Bruh's TerrainTests
//
//  Created by Jonathan Gilbert on 6/15/26.
//

import Foundation
import SwiftUI
import SwiftData
import Testing
@testable import NoMansTerrain

// Serialized: several tests build SwiftData `ModelContainer`s, which crash when created
// concurrently under Swift Testing's default parallel execution.
@Suite(.serialized)
struct NoMansTerrainTests {
    private var terrainDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("nms_terrain", isDirectory: true)
    }

    @Test
    func loadsAndAggregatesProductionTerrainLimits() async throws {
//        let minURLs = try FileManager.default.contentsOfDirectory(
//            at: terrainDirectory.appendingPathComponent("Min"),
//            includingPropertiesForKeys: nil
//        ).filter { $0.pathExtension == "xml" }
//
//        let maxURLs = try FileManager.default.contentsOfDirectory(
//            at: terrainDirectory.appendingPathComponent("Max"),
//            includingPropertiesForKeys: nil
//        ).filter { $0.pathExtension == "xml" }

        let fileLoader = FileLoader()
        let availablePresets = try await fileLoader.availablePresets()
        let settings = try await fileLoader.makeModelsOfXML()
        let aggregate = try settings.aggregate()

        #expect(!availablePresets.isEmpty)
        #expect(settings.count == availablePresets.count, "Loaded \(settings.count) of \(availablePresets.count) matched terrain pairs")

        let aggregatedMin = aggregate.min
        let aggregatedMax = aggregate.max

        #expect(aggregatedMin.seaLevel <= aggregatedMax.seaLevel)
        #expect(aggregatedMin.beachHeight <= aggregatedMax.beachHeight)
        #expect(aggregatedMin.noiseLayers.base.height <= aggregatedMax.noiseLayers.base.height)

        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("terrain-limits-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let minURL = try await fileLoader.write(terrain: .alien(.standard, .min), data: aggregatedMin, to: outputDirectory)
        let maxURL = try await fileLoader.write(terrain: .alien(.standard, .max), data: aggregatedMax, to: outputDirectory)

        #expect(FileManager.default.fileExists(atPath: minURL.path))
        #expect(FileManager.default.fileExists(atPath: maxURL.path))

        let minXML = try String(contentsOf: minURL, encoding: .utf8)
        let maxXML = try String(contentsOf: maxURL, encoding: .utf8)
        #expect(minXML.contains("Property name=\"Min\""))
        #expect(maxXML.contains("Property name=\"Max\""))
    }

    @Test
    func exportServiceWritesXMLFilePair() async throws {
        let fileLoader = FileLoader()
        let preset = try #require(try await fileLoader.availablePresets().first)
        let pair = try await fileLoader.loadTerrainPair(preset: preset)

        let urls = try await TerrainExportService.writeXMLPairToTemporaryDirectory(
            preset: preset,
            minData: pair.min,
            maxData: pair.max
        )

        #expect(urls.count == 2)
        for url in urls {
            #expect(url.pathExtension == "xml", "Exported file should be .xml: \(url.lastPathComponent)")
            #expect(FileManager.default.fileExists(atPath: url.path), "Missing exported file: \(url.path)")
            let contents = try String(contentsOf: url, encoding: .utf8)
            #expect(contents.contains("TkVoxelGeneratorData"))
        }
    }

    @Test @MainActor
    func savesAndReloadsTerrainSettingViaSwiftData() async throws {
        let fileLoader = FileLoader()
        let preset = try #require(try await fileLoader.availablePresets().first)
        let pair = try await fileLoader.loadTerrainPair(preset: preset)

        // Use an on-disk store: the SQLite "too many columns" schema failure only
        // surfaces when the store is actually created on disk, not in-memory.
        let storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("terrain-store-\(UUID().uuidString).store")
        let container = try ModelContainer(
            for: TerrainSetting.self,
            configurations: ModelConfiguration(url: storeURL)
        )
        let context = container.mainContext

        let setting = TerrainSetting(
            name: "Round Trip",
            preset: preset,
            min: TerrainMin(min: pair.min),
            max: TerrainMax(max: pair.max)
        )
        context.insert(setting)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<TerrainSetting>())
        #expect(fetched.count == 1)
        let loaded = try #require(fetched.first)
        #expect(loaded.name == "Round Trip")
        #expect(loaded.preset == preset)
        #expect(loaded.sendableMin.seaLevel == pair.min.seaLevel)
        #expect(loaded.sendableMax.noiseLayers.base.height == pair.max.noiseLayers.base.height)
    }

    @Test @MainActor
    func generateRandomBatchWritesPairForEveryPreset() async throws {
        let fileLoader = FileLoader()
        let aggregate = try await fileLoader.makeModelsOfXML().aggregate()

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("random-batch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let written = try await TerrainRandomBatch.generateAll(
            into: directory,
            globalMin: aggregate.min,
            globalMax: aggregate.max
        ) { _, _ in }

        #expect(written == TerrainPreset.all.count)

        func xmlCount(in subfolder: String) throws -> Int {
            try FileManager.default
                .contentsOfDirectory(at: directory.appendingPathComponent(subfolder), includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "xml" }
                .count
        }

        #expect(try xmlCount(in: "Min") == TerrainPreset.all.count)
        #expect(try xmlCount(in: "Max") == TerrainPreset.all.count)

        // The batch also assembles the single combined file at the directory root.
        let combinedURL = directory.appendingPathComponent(TerrainRandomBatch.combinedFileName)
        #expect(FileManager.default.fileExists(atPath: combinedURL.path))
    }

    @Test @MainActor
    func combinedFileAssemblesEveryPresetAndExcludesNonPrimeWaterWorld() async throws {
        let fileLoader = FileLoader()
        let aggregate = try await fileLoader.makeModelsOfXML().aggregate()

        let entries = TerrainPreset.all.map {
            NMSPropertySerializer.CombinedEntry(name: $0.fileBaseName, min: aggregate.min, max: aggregate.max)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("combined-\(UUID().uuidString).xml")
        try NMSPropertySerializer.writeCombined(entries, to: url)

        let xml = try String(contentsOf: url, encoding: .utf8)
        #expect(xml.hasPrefix("<?xml version=\"1.0\" encoding=\"utf-8\"?>"))
        #expect(xml.contains("template=\"cTkVoxelGeneratorSettingsArray\""))
        #expect(xml.contains("name=\"TerrainSettings\""))

        let elementCount = xml.components(separatedBy: "value=\"TkVoxelGeneratorSettingsElement\"").count - 1
        #expect(elementCount == TerrainPreset.all.count)

        // Waterworld ships only as the Prime variant.
        #expect(xml.contains("name=\"WaterworldPrime\""))
        #expect(!xml.contains("name=\"Waterworld\""))
        #expect(!xml.contains("name=\"WaterworldPurple\""))

        // Hastings produced a well-formed document.
        let parser = Foundation.XMLParser(data: Data(xml.utf8))
        #expect(parser.parse(), "Combined file should be well-formed XML")
    }

    // MARK: - Claude's Insane Terrain

    @Test @MainActor
    func claudeInsaneSetHasThirtyOneTerrainsInGameOrder() async throws {
        let aggregate = try await FileLoader().makeModelsOfXML().aggregate()
        let terrains = ClaudeInsaneTerrains.generate(base: aggregate)

        #expect(ClaudeInsaneTerrains.specs.count == TerrainPreset.all.count)
        #expect(terrains.count == 31)
        // Each insane terrain maps onto a game slot, in game order.
        #expect(terrains.map(\.preset.fileBaseName) == TerrainPreset.all.map(\.fileBaseName))
    }

    @Test @MainActor
    func claudeInsaneSetIsDeterministic() async throws {
        let aggregate = try await FileLoader().makeModelsOfXML().aggregate()
        let a = ClaudeInsaneTerrains.generate(base: aggregate)
        let b = ClaudeInsaneTerrains.generate(base: aggregate)
        #expect(a.map(\.min) == b.map(\.min))
        #expect(a.map(\.max) == b.map(\.max))
    }

    @Test @MainActor
    func claudeInsaneGridsUseSuperShapesAtMaxLOD() async throws {
        let aggregate = try await FileLoader().makeModelsOfXML().aggregate()
        let terrains = ClaudeInsaneTerrains.generate(base: aggregate)

        func isSuper(_ t: NoiseGridType) -> Bool {
            t.isSuperFormula || t == .superPrimitive || t == .superPrimitiveRandom
        }

        for terrain in terrains {
            for data in [terrain.min, terrain.max] {
                // The headline grids use SuperFormula / SuperPrimitive shapes.
                #expect(isSuper(data.gridLayers.small.noiseGridType))
                #expect(isSuper(data.gridLayers.large.noiseGridType))
                // Grid LODs pinned to the max-safe value (3); noise layers to theirs (4).
                #expect(data.gridLayers.small.maximumLOD == TerrainFieldDocLimits.Grid.maximumLOD.upperBound)
                #expect(data.noiseLayers.base.maximumLOD == TerrainFieldDocLimits.UberLayer.maximumLOD.upperBound)
                // Layers are activated so the chaos actually renders.
                #expect(data.noiseLayers.base.active)
                #expect(data.gridLayers.small.active)
            }
        }
    }

    @Test @MainActor
    func claudeInsaneCombinedExportIsWellFormedWith31Elements() async throws {
        let aggregate = try await FileLoader().makeModelsOfXML().aggregate()
        let entries = ClaudeInsaneTerrains.combinedEntries(base: aggregate)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("insane-\(UUID().uuidString).MXML")
        try NMSPropertySerializer.writeCombined(entries, to: url)

        let xml = try String(contentsOf: url, encoding: .utf8)
        let elementCount = xml.components(separatedBy: "value=\"TkVoxelGeneratorSettingsElement\"").count - 1
        #expect(elementCount == 31)
        #expect(Foundation.XMLParser(data: Data(xml.utf8)).parse(), "Insane combined file should be well-formed XML")
    }

    // MARK: - Region mask editor

    @Test
    func regionMaskCoverageApproximatesRatio() {
        let layer = RegionLayerState(id: "t", name: "T", colorIndex: 0, active: true,
                                     ratio: 0.35, scale: 6, gain: 2, hasGain: true, elevation: 0)
        let res = 64
        var covered = 0
        for j in 0..<res {
            for i in 0..<res {
                let x = Double(i) / Double(res) * RegionMask.worldSpan
                let y = Double(j) / Double(res) * RegionMask.worldSpan
                if RegionMask.mask(layer, x: x, y: y) > 0.5 { covered += 1 }
            }
        }
        let frac = Double(covered) / Double(res * res)
        #expect(abs(frac - 0.35) < 0.12, "Mask coverage \(frac) should be near the ratio 0.35")
    }

    @Test
    func regionAutoTierMakesEveryActiveLayerVisible() {
        let layers = (0..<8).map { i in
            RegionLayerState(id: "L\(i)", name: "L\(i)", colorIndex: i, active: true,
                             ratio: 0.9, scale: 5, gain: 2, hasGain: true, elevation: 0)
        }
        let tiered = RegionFieldSampler.autoTier(layers)
        let field = RegionFieldSampler.sample(layers: tiered, resolution: 40)
        for layer in tiered where layer.active {
            #expect((field.winCounts[layer.id] ?? 0) > 0, "\(layer.id) should win some cells after auto-tier")
        }
    }

    @Test
    func regionFieldIsDeterministic() {
        let layers = (0..<5).map { i in
            RegionLayerState(id: "L\(i)", name: "L\(i)", colorIndex: i, active: true,
                             ratio: 0.3 + 0.1 * Double(i), scale: Double(2 + i * 3), gain: 2,
                             hasGain: true, elevation: Double(i) * 10)
        }
        let a = RegionFieldSampler.sample(layers: layers, resolution: 24)
        let b = RegionFieldSampler.sample(layers: layers, resolution: 24)
        #expect(a.winCounts == b.winCounts)
    }

    @Test
    func presetListExposesOnlyWaterWorldPrime() {
        let waterWorld = TerrainPreset.all.filter { $0.kind == .waterworld }
        #expect(waterWorld.count == 1)
        #expect(waterWorld.first?.category == .prime)
    }

    // MARK: - Workflow A

    @Test @MainActor
    func safeDefaultsWidenToWidestOfAggregatedAndDocumented() async throws {
        let aggregate = try await FileLoader().makeModelsOfXML().aggregate()

        var minData = aggregate.min
        var maxData = aggregate.max
        TerrainEditorOperations.applySafeDefaults(min: &minData, max: &maxData)

        // Documented field (UberLayer.width = 0...9999): widened to the lower/higher of
        // the aggregated value and the documented bound.
        let docWidth = TerrainFieldDocLimits.UberLayer.width
        #expect(minData.noiseLayers.base.width == Swift.min(aggregate.min.noiseLayers.base.width, docWidth.lowerBound))
        #expect(maxData.noiseLayers.base.width == Swift.max(aggregate.max.noiseLayers.base.width, docWidth.upperBound))
        #expect(minData.noiseLayers.base.width <= maxData.noiseLayers.base.width)

        // Undocumented root scalar is left at the aggregated value.
        #expect(minData.seaLevel == aggregate.min.seaLevel)
        #expect(maxData.seaLevel == aggregate.max.seaLevel)
    }

    @Test
    func noiseGridTypeDetectsSuperFormulaVariants() {
        #expect(NoiseGridType.superFormula.isSuperFormula)
        #expect(NoiseGridType.superFormula03.isSuperFormula)
        #expect(NoiseGridType.superFormulaRandom.isSuperFormula)
        #expect(!NoiseGridType.superPrimitive.isSuperFormula)
        #expect(!NoiseGridType.sphere.isSuperFormula)
    }

    @Test @MainActor
    func playgroundMinMaxBindingsTrackTheSelectedSet() {
        let state = SuperFormulaEditorState()

        state.showingMax = false
        state.formula1Binding.wrappedValue = TkNoiseSuperFormulaData(formM: 1, formN1: 1, formN2: 1, formN3: 1)
        #expect(state.minFormula1.formM == 1)

        state.showingMax = true
        state.formula1Binding.wrappedValue = TkNoiseSuperFormulaData(formM: 9, formN1: 9, formN2: 9, formN3: 9)
        #expect(state.maxFormula1.formM == 9)
        #expect(state.minFormula1.formM == 1)  // editing Max leaves Min untouched
    }

    @Test
    func absoluteBoundsSnapsDocumentedFieldsToLimits() async throws {
        let aggregate = try await FileLoader().makeModelsOfXML().aggregate()
        var minData = aggregate.min
        var maxData = aggregate.max
        TerrainEditorOperations.applyAbsoluteBounds(min: &minData, max: &maxData)

        let docWidth = TerrainFieldDocLimits.UberLayer.width
        #expect(minData.noiseLayers.base.width == docWidth.lowerBound)
        #expect(maxData.noiseLayers.base.width == docWidth.upperBound)

        let gridYaw = TerrainFieldDocLimits.Grid.yaw
        #expect(minData.gridLayers.small.yaw == gridYaw.lowerBound)
        #expect(maxData.gridLayers.small.yaw == gridYaw.upperBound)

        // Undocumented root scalar is untouched.
        #expect(minData.seaLevel == aggregate.min.seaLevel)
        #expect(maxData.seaLevel == aggregate.max.seaLevel)
    }

    @Test
    func preservingActiveKeepsActiveFlagsButTakesOtherFields() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)

        var previous = pair.min
        previous.gridLayers.small.active = true
        previous.gridLayers.small.turbulenceNoiseLayer.active = false
        previous.noiseLayers.base.active = true
        previous.features.river.active = false
        previous.caves.underground.mouth.active = true

        var updated = pair.max
        updated.gridLayers.small.active = false
        updated.gridLayers.small.turbulenceNoiseLayer.active = true
        updated.noiseLayers.base.active = false
        updated.features.river.active = true
        updated.caves.underground.mouth.active = false
        updated.gridLayers.small.yaw = 77  // non-active field should survive

        let result = updated.preservingActive(from: previous)

        // `active` flags (including nested) come from `previous`.
        #expect(result.gridLayers.small.active == true)
        #expect(result.gridLayers.small.turbulenceNoiseLayer.active == false)
        #expect(result.noiseLayers.base.active == true)
        #expect(result.features.river.active == false)
        #expect(result.caves.underground.mouth.active == true)
        // Everything else comes from the mutated value.
        #expect(result.gridLayers.small.yaw == 77)
    }

    @Test
    func applyingMaxLODPinsEveryLayerToItsMax() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)

        var data = pair.min
        data.noiseLayers.base.maximumLOD = 1
        data.gridLayers.small.maximumLOD = 1
        data.gridLayers.small.turbulenceNoiseLayer.maximumLOD = 1
        data.features.river.maximumLOD = 1
        data.caves.underground.mouth.maximumLOD = 1

        let result = data.applyingMaxLOD()

        #expect(result.noiseLayers.base.maximumLOD == 4)
        #expect(result.noiseLayers.continent.maximumLOD == 4)
        #expect(result.gridLayers.small.maximumLOD == 3)
        #expect(result.gridLayers.small.turbulenceNoiseLayer.maximumLOD == 4)
        #expect(result.gridLayers.resourcesEmeril.maximumLOD == 3)
        #expect(result.features.river.maximumLOD == 3)
        #expect(result.caves.underground.mouth.maximumLOD == 3)
        #expect(result.caves.underground.tunnel.maximumLOD == 3)
    }

    @Test @MainActor
    func fullSettingsExportUsesOneTerrainForAllSlots() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)

        var minData = pair.min; minData.seaLevel = 123.456
        var maxData = pair.max; maxData.seaLevel = 789.012

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("full-\(UUID().uuidString).MXML")
        try TerrainExportService.writeFullSettings(minData: minData, maxData: maxData, to: url)

        let xml = try String(contentsOf: url, encoding: .utf8)
        let elementCount = xml.components(separatedBy: "value=\"TkVoxelGeneratorSettingsElement\"").count - 1
        #expect(elementCount == TerrainPreset.all.count)

        // The single terrain's Min/Max sea level appears once per slot.
        let minLine = "name=\"SeaLevel\" value=\"\(String(format: "%.6f", 123.456))\""
        let maxLine = "name=\"SeaLevel\" value=\"\(String(format: "%.6f", 789.012))\""
        #expect(xml.components(separatedBy: minLine).count - 1 == TerrainPreset.all.count)
        #expect(xml.components(separatedBy: maxLine).count - 1 == TerrainPreset.all.count)

        // Game order preserved (FloatingIslands before GrandCanyon) and Waterworld guarded.
        let fi = try #require(xml.range(of: "name=\"FloatingIslands\" value=\"TkVoxelGeneratorSettingsElement\""))
        let gc = try #require(xml.range(of: "name=\"GrandCanyon\" value=\"TkVoxelGeneratorSettingsElement\""))
        #expect(fi.lowerBound < gc.lowerBound)
        #expect(xml.contains("name=\"WaterworldPrime\""))
        #expect(!xml.contains("name=\"Waterworld\""))

        #expect(Foundation.XMLParser(data: Data(xml.utf8)).parse())
    }

    @Test
    func namedSplitExportWritesFilesNamedAfterTerrain() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let urls = try TerrainExportService.writeNamedSplitPair(
            name: "My Cool World", minData: pair.min, maxData: pair.max, to: dir
        )

        #expect(urls.map(\.lastPathComponent) == ["MyCoolWorld_Min.xml", "MyCoolWorld_Max.xml"])
        for url in urls {
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(try String(contentsOf: url, encoding: .utf8).contains("TkVoxelGeneratorData"))
        }
    }

    // MARK: - Terrain Settings folders

    /// A fresh, isolated container per test backed by a **unique on-disk** store.
    /// In-memory containers intermittently crash on creation under the serialized suite;
    /// the on-disk store pattern (also used by the schema tests) has been reliable. Each
    /// test keeps the returned container alive for its duration.
    @MainActor
    private func makeContainer() throws -> ModelContainer {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nmt-test-\(UUID().uuidString).store")
        return try ModelContainer(
            for: TerrainSetting.self, TerrainSettingsFolder.self, TerrainSlot.self,
            configurations: ModelConfiguration(url: url)
        )
    }

    @Test @MainActor
    func folderWithMixedSlotsRoundTripsOnDisk() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)

        // On-disk store proves the additive 3-model schema actually loads.
        let storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-store-\(UUID().uuidString).store")
        let container = try ModelContainer(
            for: TerrainSetting.self, TerrainSettingsFolder.self, TerrainSlot.self,
            configurations: ModelConfiguration(url: storeURL)
        )
        let context = container.mainContext

        let terrain = TerrainSetting(
            name: "Linked", preset: preset,
            min: TerrainMin(min: pair.min), max: TerrainMax(max: pair.max), isCustom: true
        )
        context.insert(terrain)

        let folder = TerrainSettingsFolder(name: "Set")
        context.insert(folder)
        let s0 = TerrainSlot(presetOrder: 0); s0.folder = folder; context.insert(s0)
        let s1 = TerrainSlot(presetOrder: 1); s1.folder = folder; context.insert(s1)
        s0.adopt(terrain.makeCopy())
        var snapMin = pair.min; snapMin.seaLevel = 99.0
        s1.setSnapshot(min: snapMin, max: pair.max, label: "Snap")
        try context.save()

        let fetched = try #require(try context.fetch(FetchDescriptor<TerrainSettingsFolder>()).first)
        let ordered = fetched.orderedSlots
        #expect(ordered.count == 2)
        // Every filled slot is a reference to exactly one owned terrain.
        #expect(ordered[0].terrain != nil)
        #expect(ordered[0].displayLabel == "Linked")
        #expect(ordered[0].resolvedMin?.seaLevel == pair.min.seaLevel)
        #expect(ordered[1].terrain != nil)
        #expect(ordered[1].resolvedMin?.seaLevel == 99.0)
        // A folder-owned terrain is not a library item, so it stays out of the sidebar.
        #expect(ordered[0].terrain?.isLibraryTerrain == false)
        #expect(terrain.isLibraryTerrain)
    }

    @Test @MainActor
    func folderSlotSnapshotStaysIndependentOfSidebarTerrain() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)
        let storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("indep-\(UUID().uuidString).store")
        let container = try ModelContainer(
            for: TerrainSetting.self, TerrainSettingsFolder.self, TerrainSlot.self,
            configurations: ModelConfiguration(url: storeURL)
        )
        let context = container.mainContext

        let setting = TerrainSetting(
            name: "Src", preset: preset,
            min: TerrainMin(min: pair.min), max: TerrainMax(max: pair.max), isCustom: true
        )
        context.insert(setting)
        let folder = TerrainSettingsFolder(name: "F"); context.insert(folder)
        let slot = TerrainSlot(presetOrder: 0); slot.folder = folder; context.insert(slot)

        // "Copy" the sidebar terrain into the slot as an independent snapshot (what drag-in does).
        slot.setSnapshot(min: setting.sendableMin, max: setting.sendableMax, label: setting.name)
        let slotSea = try #require(slot.resolvedMin?.seaLevel)
        #expect(slotSea == pair.min.seaLevel)

        // Editing the SIDEBAR terrain must NOT change the folder slot.
        var edited = setting.sendableMin; edited.seaLevel = slotSea + 500
        setting.replaceAllSections(min: edited, max: setting.sendableMax)
        #expect(slot.resolvedMin?.seaLevel == slotSea)

        // Editing the FOLDER slot must NOT change the sidebar terrain.
        let settingSea = setting.sendableMin.seaLevel
        var slotEdit = try #require(slot.resolvedMin); slotEdit.seaLevel = slotSea + 1234
        slot.setSnapshot(min: slotEdit, max: try #require(slot.resolvedMax), label: setting.name)
        #expect(setting.sendableMin.seaLevel == settingSea)
        #expect(slot.resolvedMin?.seaLevel == slotSea + 1234)
    }

    @Test @MainActor
    func deletingLibraryTerrainLeavesTheFolderCopyIntact() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)
        let container = try makeContainer()
        let context = container.mainContext

        let terrain = TerrainSetting(name: "L", preset: preset, min: TerrainMin(min: pair.min), max: TerrainMax(max: pair.max))
        context.insert(terrain)
        let folder = TerrainSettingsFolder(name: "Set")
        context.insert(folder)
        let slot = TerrainSlot(presetOrder: 0); slot.folder = folder; context.insert(slot)
        slot.adopt(terrain.makeCopy())
        try context.save()
        #expect(slot.isFilled)

        // The folder owns its own copy, so deleting the library terrain leaves it untouched.
        context.delete(terrain)
        try context.save()
        #expect(slot.isFilled)
        #expect(slot.resolvedMin?.seaLevel == pair.min.seaLevel)
    }

    /// A store written by the old design (whole-terrain JSON inlined on the slot) must come
    /// forward to the reference model with its values intact.
    @Test @MainActor
    func legacySlotSnapshotMigratesToAReferencedTerrain() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)
        let container = try makeContainer()
        let context = container.mainContext

        let folder = TerrainSettingsFolder(name: "Legacy")
        context.insert(folder)
        let slot = TerrainSlot(presetOrder: 3); slot.folder = folder; context.insert(slot)

        // Hand-write the legacy storage the way the old code did.
        var legacyMin = pair.min; legacyMin.seaLevel = 4242
        slot.snapshotMinData = try JSONEncoder().encode(legacyMin)
        slot.snapshotMaxData = try JSONEncoder().encode(pair.max)
        slot.label = "Old Slot"
        try context.save()
        #expect(slot.terrain == nil)

        slot.migrateLegacyStorageIfNeeded()
        try context.save()

        #expect(slot.terrain != nil)
        #expect(slot.displayLabel == "Old Slot")
        #expect(slot.resolvedMin?.seaLevel == 4242)
        #expect(slot.snapshotMinData == nil)   // legacy storage drained
        #expect(slot.snapshotMaxData == nil)
        // Running it again must not duplicate or clobber anything.
        slot.migrateLegacyStorageIfNeeded()
        #expect(slot.resolvedMin?.seaLevel == 4242)
    }

    // MARK: - Compare All

    @Test
    func compareDefaultColumnsAreGridSmallAndLargeIsActive() {
        let columns = TerrainCompare.defaultColumnIDs.compactMap(CompareColumn.init(id:))
        #expect(columns.count == 2)
        #expect(columns.allSatisfy(TerrainCompare.isValid))
        #expect(TerrainCompare.title(for: columns[0]) == "Small ▸ IsActive")
        #expect(TerrainCompare.title(for: columns[1]) == "Large ▸ IsActive")
        #expect(TerrainCompare.qualifiedTitle(for: columns[0]) == "Grid ▸ Small ▸ IsActive")
    }

    /// The editor reuses one content view for a layer and for its Turbulence / SuperFormula /
    /// SuperPrimitive sub-sections; a scope prefix is what points those at the right columns.
    @Test
    func compareScopePrefixResolvesSubSectionColumns() {
        let plain = CompareScope(layerID: "grid.small")
        #expect(plain.column(for: "active").fieldID == "active")
        #expect(TerrainCompare.isValid(plain.column(for: "active")))

        let turb = CompareScope(layerID: "grid.small", prefix: "turb")
        #expect(turb.column(for: "active").fieldID == "turbActive")
        #expect(TerrainCompare.isValid(turb.column(for: "active")))
        #expect(TerrainCompare.isValid(CompareScope(layerID: "grid.large", prefix: "sf1").column(for: "formM")))
        #expect(TerrainCompare.isValid(CompareScope(layerID: "grid.large", prefix: "sp").column(for: "cornerRadiusXY")))

        // Turbulence exists only on grid layers, so the same field is invalid on a noise layer.
        #expect(!TerrainCompare.isValid(CompareScope(layerID: "noise.base", prefix: "turb").column(for: "active")))
    }

    @Test
    func compareReadsValuesAndSpotsIdenticalFields() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)
        let column = try #require(CompareColumn(id: "grid.small|active"))

        var a = pair.min
        a.gridLayers.small.active = true
        var b = pair.min
        b.gridLayers.small.active = false
        #expect(TerrainCompare.value(of: column, in: a) == "✅")
        #expect(TerrainCompare.value(of: column, in: b) == "❌")

        // Every slot agreeing ⇒ nothing to compare.
        let same = [TerrainCompare.SlotPair(name: "1", min: a, max: pair.max),
                    TerrainCompare.SlotPair(name: "2", min: a, max: pair.max)]
        #expect(TerrainCompare.isIdenticalAcrossSlots(column, same))

        // One slot differing ⇒ offerable.
        let differing = [TerrainCompare.SlotPair(name: "1", min: a, max: pair.max),
                         TerrainCompare.SlotPair(name: "2", min: b, max: pair.max)]
        #expect(!TerrainCompare.isIdenticalAcrossSlots(column, differing))

        // A single slot has nothing to differ from.
        #expect(!TerrainCompare.isIdenticalAcrossSlots(column, [same[0]]))
    }

    /// A column addresses (layer × field); it must be rejected when that layer's model lacks it.
    @Test
    func compareRejectsFieldsAbsentFromALayersModel() {
        #expect(TerrainCompare.isValid(CompareColumn(layerID: "noise.base", fieldID: "slopeGain")))
        // slopeGain is a noise-only field, so it does not exist on a feature layer.
        #expect(!TerrainCompare.isValid(CompareColumn(layerID: "feature.river", fieldID: "slopeGain")))
        #expect(CompareColumn(id: "malformed") == nil)
    }

    /// Double-clicking a Compare All cell opens the editor at the tab holding that field. The
    /// routing is by row id, so every registry row must name a section the editor knows and a
    /// leaf that some tab actually offers — otherwise the double-click silently lands on General.
    ///
    /// These leaves mirror the tab enums in TerrainTabbedEditors.swift. Adding a spreadsheet row
    /// without adding its tab breaks this test, which is the point.
    @Test
    func everyCompareRowRoutesToAnEditorTab() {
        let tabs: [String: Set<String>] = [
            "noise": ["base", "hill", "mountain", "rock", "underWater", "texture", "elevation", "continent"],
            "grid": ["small", "large", "heridium", "iridium", "copper", "nickel",
                     "aluminium", "gold", "emeril"],
            "feature": ["river", "crater", "arches", "archesSmall", "blobs", "blobsSmall", "substance"],
            "cave": ["mouth", "tunnel"],
        ]
        for row in TerrainSpreadsheet.rows {
            let parts = row.id.split(separator: ".", maxSplits: 1)
            #expect(parts.count == 2, "row \(row.id) has no section prefix")
            guard parts.count == 2, let leaves = tabs[String(parts[0])] else {
                Issue.record("row \(row.id) is in no editor section")
                continue
            }
            #expect(leaves.contains(String(parts[1])), "row \(row.id) has no editor tab")
        }
        // And nothing claims a tab that no row backs.
        let rowIDs = Set(TerrainSpreadsheet.rows.map(\.id))
        for (section, leaves) in tabs {
            for leaf in leaves {
                #expect(rowIDs.contains("\(section).\(leaf)"), "tab \(section).\(leaf) has no row")
            }
        }
    }

    /// Compare All sorts by any column. `Table`'s built-in sorting needs a key path, which a
    /// runtime-chosen field cannot supply, so this comparator carries the whole behaviour.
    @Test
    func compareSortOrdersFieldsNumericallyAndReverses() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)
        let column = try #require(CompareColumn(id: "grid.small|minWidth"))

        func row(_ name: String, _ width: Double, isMin: Bool = true) -> CompareRow {
            var d = pair.min
            d.gridLayers.small.minWidth = width
            return CompareRow(id: "\(name)-\(width)", slotOrder: 0, slotName: name,
                              limit: isMin ? "Min" : "Max", data: d, isMin: isMin, isOffset: false)
        }

        // 9 vs 10 is the case a plain string sort gets wrong.
        let rows = [row("c", 10), row("a", 9), row("b", 100)]
        let ascending = rows.sorted(using: [CompareRowSort(key: .field(column))])
        #expect(ascending.map(\.slotName) == ["a", "c", "b"])

        let descending = rows.sorted(using: [CompareRowSort(key: .field(column), order: .reverse)])
        #expect(descending.map(\.slotName) == ["b", "c", "a"])
    }

    /// Sorting by slot must keep each slot's Min directly above its Max — they are a range, and
    /// splitting them makes the sheet unreadable.
    @Test
    func compareSortBySlotKeepsMinAboveItsMax() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let p = try await FileLoader().loadTerrainPair(preset: preset)

        func row(_ name: String, isMin: Bool) -> CompareRow {
            CompareRow(id: "\(name)-\(isMin)", slotOrder: 0, slotName: name,
                       limit: isMin ? "Min" : "Max", data: isMin ? p.min : p.max,
                       isMin: isMin, isOffset: false)
        }

        let rows = [row("Beta", isMin: false), row("Alpha", isMin: false),
                    row("Beta", isMin: true), row("Alpha", isMin: true)]
        let sorted = rows.sorted(using: [CompareRowSort(key: .slot)])
        #expect(sorted.map { "\($0.slotName).\($0.limit)" }
                == ["Alpha.Min", "Alpha.Max", "Beta.Min", "Beta.Max"])
    }

    @Test @MainActor
    func folderExportEmitsGameOrderedSlots() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)
        let container = try makeContainer()
        let context = container.mainContext

        let folder = TerrainSettingsFolder(name: "Set")
        context.insert(folder)
        for order in 0..<TerrainPreset.all.count {
            let slot = TerrainSlot(presetOrder: order); slot.folder = folder; context.insert(slot)
            var minData = pair.min; minData.seaLevel = Double(order)  // unique per slot
            slot.setSnapshot(min: minData, max: pair.max, label: "S\(order)")
        }
        try context.save()
        #expect(folder.allFilled)

        let entries = TerrainExportService.folderEntries(folder)
        #expect(entries.count == TerrainPreset.all.count)
        for (i, entry) in entries.enumerated() {
            #expect(entry.name == TerrainPreset.all[i].fileBaseName)
            #expect(entry.min.seaLevel == Double(i))
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-\(UUID().uuidString).MXML")
        try NMSPropertySerializer.writeCombined(entries, to: url)
        let xml = try String(contentsOf: url, encoding: .utf8)
        #expect(xml.components(separatedBy: "value=\"TkVoxelGeneratorSettingsElement\"").count - 1 == TerrainPreset.all.count)
        #expect(Foundation.XMLParser(data: Data(xml.utf8)).parse())
    }

    @Test @MainActor
    func folderAllFilledGateFlipsOnlyWhenComplete() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)
        let container = try makeContainer()
        let context = container.mainContext

        let folder = TerrainSettingsFolder(name: "Set")
        context.insert(folder)
        var slots: [TerrainSlot] = []
        for order in 0..<TerrainPreset.all.count {
            let slot = TerrainSlot(presetOrder: order); slot.folder = folder; context.insert(slot)
            slots.append(slot)
        }
        try context.save()
        #expect(folder.filledCount == 0)
        #expect(!folder.allFilled)

        for (i, slot) in slots.enumerated() {
            slot.setSnapshot(min: pair.min, max: pair.max, label: "x")
            #expect(folder.allFilled == (i == slots.count - 1))
        }
        #expect(folder.filledCount == TerrainPreset.all.count)
    }

    @Test
    func changedSectionsDetectsOnlyEditedSection() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)

        var gridEdit = pair.min
        gridEdit.gridLayers.small.yaw += 10
        #expect(Set(TerrainSetting.changedSections(old: pair.min, new: gridEdit).keys) == [.grid])

        var rootEdit = pair.min
        rootEdit.seaLevel += 1
        #expect(Set(TerrainSetting.changedSections(old: pair.min, new: rootEdit).keys) == [.root])

        #expect(TerrainSetting.changedSections(old: pair.min, new: pair.min).isEmpty)
    }

    @Test @MainActor
    func granularSectionWritePersistsAndLeavesOthersIntact() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)
        let container = try makeContainer()
        let context = container.mainContext

        let setting = TerrainSetting(
            name: "S", preset: preset,
            min: TerrainMin(min: pair.min), max: TerrainMax(max: pair.max)
        )
        context.insert(setting)
        try context.save()

        var edited = pair.min
        edited.gridLayers.small.yaw = 42
        setting.applySections(TerrainSetting.changedSections(old: pair.min, new: edited), to: .min)
        try context.save()

        let reloaded = try #require(try context.fetch(FetchDescriptor<TerrainSetting>()).first)
        #expect(reloaded.sendableMin.gridLayers.small.yaw == 42)
        // Untouched sections survive the granular write.
        #expect(reloaded.sendableMin.noiseLayers.base.height == pair.min.noiseLayers.base.height)
        #expect(reloaded.sendableMax.seaLevel == pair.max.seaLevel)
    }

    @Test @MainActor
    func duplicatingTerrainProducesIndependentCopy() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)
        let container = try makeContainer()
        let context = container.mainContext

        let original = TerrainSetting(
            name: "Orig", preset: preset,
            min: TerrainMin(min: pair.min), max: TerrainMax(max: pair.max)
        )
        context.insert(original)
        try context.save()

        // Duplicate the way the sidebar's "Duplicate" action does.
        let copy = TerrainSetting(
            name: "Orig copy", preset: original.preset,
            min: TerrainMin(min: original.sendableMin), max: TerrainMax(max: original.sendableMax),
            isCustom: original.isCustom
        )
        context.insert(copy)
        try context.save()
        #expect(copy.sendableMin.seaLevel == original.sendableMin.seaLevel)

        // Editing the copy must not affect the original.
        var edited = copy.sendableMin
        edited.seaLevel = 9999
        copy.replaceAllSections(min: edited, max: copy.sendableMax)
        try context.save()

        #expect(try context.fetch(FetchDescriptor<TerrainSetting>()).count == 2)
        #expect(original.sendableMin.seaLevel != 9999)
        #expect(copy.sendableMin.seaLevel == 9999)
    }

    @Test @MainActor
    func sessionApplyPersistsEditsToSetting() async throws {
        let preset = try #require(try await FileLoader().availablePresets().first)
        let pair = try await FileLoader().loadTerrainPair(preset: preset)

        let container = try makeContainer()
        let context = container.mainContext
        let setting = TerrainSetting(
            name: "Auto", preset: preset,
            min: TerrainMin(min: pair.min), max: TerrainMax(max: pair.max)
        )
        context.insert(setting)
        try context.save()

        // Mimic the autosave path: edit the session, apply to the backing setting, save.
        let session = TerrainEditorSession.fromSetting(setting)
        session.minDataBinding.nested(\.seaLevel).wrappedValue = 42.5
        session.apply(to: setting)
        try context.save()

        let fetched = try #require(try context.fetch(FetchDescriptor<TerrainSetting>()).first)
        #expect(fetched.sendableMin.seaLevel == 42.5)
    }

    @Test @MainActor
    func activateAllTurnsOnEveryActiveToggle() async throws {
        let fileLoader = FileLoader()
        let preset = try #require(try await fileLoader.availablePresets().first)
        let pair = try await fileLoader.loadTerrainPair(preset: preset)

        var data = pair.min
        TerrainEditorOperations.activateAll(&data)

        #expect(data.noiseLayers.base.active)
        #expect(data.noiseLayers.continent.active)
        #expect(data.gridLayers.small.active)
        #expect(data.gridLayers.resourcesEmeril.active)
        #expect(data.gridLayers.large.turbulenceNoiseLayer.active)
        #expect(data.features.river.active)
        #expect(data.features.substance.active)
        #expect(data.caves.underground.mouth.active)
        #expect(data.caves.underground.tunnel.active)
    }

    @Test @MainActor
    func terrainEditorSessionNestedBindingsMutateValues() async throws {
        let fileLoader = FileLoader()
        let presets = try await fileLoader.availablePresets()
        let preset = try #require(presets.first)
        let pair = try await fileLoader.loadTerrainPair(preset: preset)
        let session = TerrainEditorSession.fromBundle(preset: preset, pair: pair)

        let originalSeaLevel = session.minData.seaLevel
        session.minDataBinding.nested(\.seaLevel).wrappedValue = originalSeaLevel + 1.25

        #expect(session.minData.seaLevel == originalSeaLevel + 1.25)

        mutatePair(session.minDataBinding, session.maxDataBinding) { min, max in
            TerrainEditorOperations.randomizeRootScalars(
                minData: &min,
                maxData: &max,
                refMin: pair.min,
                refMax: pair.max
            )
        }

        #expect(session.minData.seaLevel != originalSeaLevel)
    }

    // MARK: - Smart region mix

    @Test
    func smartRegionMixActivatesEveryLayerAndNeverReachesFullCoverage() async throws {
        let fileLoader = FileLoader()
        let preset = try #require(try await fileLoader.availablePresets().first)
        let pair = try await fileLoader.loadTerrainPair(preset: preset)

        var mn = pair.min
        var mx = pair.max
        var rng = SeededGenerator(seed: 0xBADF00D) // deterministic so the test can't flake
        SmartRegionMix.apply(min: &mn, max: &mx, using: &rng)

        // Every layer the Region Mixer controls is turned on and its coverage sits in a
        // sane band — never pinned to full (100%) — with Min ≤ Max, on both files.
        func check(_ active: (Bool, Bool), coverage: (Double, Double), _ label: String) {
            #expect(active.0 && active.1, "\(label) should be active on both Min and Max")
            for c in [coverage.0, coverage.1] {
                #expect(c > 0 && c < 1.0, "\(label) coverage \(c) should be within (0, 1)")
                #expect(c <= 0.8 + 1e-9, "\(label) coverage \(c) should stay under the 0.8 ceiling")
            }
            #expect(coverage.0 <= coverage.1, "\(label) Min coverage should be ≤ Max")
        }

        for kp in [\NoiseLayers.base, \.mountain, \.underWater, \.continent] {
            check((mn.noiseLayers[keyPath: kp].active, mx.noiseLayers[keyPath: kp].active),
                  coverage: (mn.noiseLayers[keyPath: kp].regionRatio, mx.noiseLayers[keyPath: kp].regionRatio),
                  "noise.\(kp)")
        }
        for kp in [\GridLayers.small, \.large, \.resourcesGold] {
            check((mn.gridLayers[keyPath: kp].active, mx.gridLayers[keyPath: kp].active),
                  coverage: (mn.gridLayers[keyPath: kp].regionRatio, mx.gridLayers[keyPath: kp].regionRatio),
                  "grid.\(kp)")
        }
        for kp in [\Features.river, \.crater, \.substance] {
            check((mn.features[keyPath: kp].active, mx.features[keyPath: kp].active),
                  coverage: (mn.features[keyPath: kp].ratio, mx.features[keyPath: kp].ratio),
                  "feature.\(kp)")
        }
        check((mn.caves.underground.mouth.active, mx.caves.underground.mouth.active),
              coverage: (mn.caves.underground.mouth.ratio, mx.caves.underground.mouth.ratio), "cave.mouth")
        check((mn.caves.underground.tunnel.active, mx.caves.underground.tunnel.active),
              coverage: (mn.caves.underground.tunnel.ratio, mx.caves.underground.tunnel.ratio), "cave.tunnel")

        // Feature patch size (RegionSize) stays in its own native band, not the 0.95…19.95
        // RegionScale band — proving the feature path isn't confused with noise/grid.
        #expect(mn.features.river.regionSize >= 10 && mx.features.river.regionSize <= 4000)
    }

    // MARK: - Spreadsheet column registry

    @Test
    func spreadsheetRegistryResolvesColumnsPerModel() async throws {
        // 26 rows, in order, flat.
        #expect(TerrainSpreadsheet.rows.count == 26)
        #expect(TerrainSpreadsheet.rows.first?.name == "Base")
        #expect(TerrainSpreadsheet.rows.last?.name == "Tunnel")

        // Column ids are unique (no duplicate VoxelType etc.).
        let ids = TerrainSpreadsheet.columns.map(\.id)
        #expect(Set(ids).count == ids.count)

        let noise = try #require(TerrainSpreadsheet.rows.first { $0.id == "noise.base" })
        let grid = try #require(TerrainSpreadsheet.rows.first { $0.id == "grid.small" })
        let feature = try #require(TerrainSpreadsheet.rows.first { $0.id == "feature.river" })

        func col(_ id: String) throws -> SpreadsheetColumn {
            try #require(TerrainSpreadsheet.columns.first { $0.id == id })
        }
        // Shared field → present in all three model kinds (one column).
        #expect(try col("voxelType").cell(for: noise.base) != nil)
        #expect(try col("voxelType").cell(for: grid.base) != nil)
        #expect(try col("voxelType").cell(for: feature.base) != nil)
        // Model-specific fields → present only where the field exists (grayed elsewhere).
        #expect(try col("regionGain").cell(for: noise.base) != nil)
        #expect(try col("regionGain").cell(for: grid.base) == nil)
        #expect(try col("turbActive").cell(for: grid.base) != nil)
        #expect(try col("turbActive").cell(for: noise.base) == nil)
        #expect(try col("ratio").cell(for: feature.base) != nil)
        #expect(try col("ratio").cell(for: noise.base) == nil)

        // A resolved cell key path actually addresses the right nested field, with no clamp.
        let pair = try await FileLoader().loadTerrainPair(preset: #require(try await FileLoader().availablePresets().first))
        var data = pair.min
        if case .double(let kp)? = try col("regionRatio").cell(for: noise.base) {
            data[keyPath: kp] = 999.0 // far past the safe range — allowed
            #expect(data.noiseLayers.base.regionRatio == 999.0)
        } else {
            Issue.record("regionRatio should resolve to a double cell for a noise row")
        }
    }

    // MARK: - Combined settings reader (Import Terrain Folder)

    @Test
    func combinedSettingsReaderRoundTripsAndRejectsBadFiles() async throws {
        let fileLoader = FileLoader()
        let preset = try #require(try await fileLoader.availablePresets().first)
        let pair = try await fileLoader.loadTerrainPair(preset: preset)

        // Write a 2-entry combined file, then read it back through the new reader.
        let entries = [
            NMSPropertySerializer.CombinedEntry(name: "Alpha", min: pair.min, max: pair.max),
            NMSPropertySerializer.CombinedEntry(name: "Beta", min: pair.max, max: pair.min),
        ]
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("combined-\(UUID().uuidString).MXML")
        try NMSPropertySerializer.writeCombined(entries, to: url)

        let read = try await fileLoader.loadCombinedSettings(from: url)
        #expect(read.count == 2)
        #expect(Set(read.map(\.name)) == ["Alpha", "Beta"])
        let alpha = try #require(read.first { $0.name == "Alpha" })
        // Values survive the round trip (serializer writes %.6f, so compare with tolerance).
        #expect(abs(alpha.min.seaLevel - pair.min.seaLevel) < 0.001)
        #expect(abs(alpha.max.noiseLayers.base.height - pair.max.noiseLayers.base.height) < 0.001)

        // A file that isn't a cTkVoxelGeneratorSettingsArray is rejected.
        await #expect(throws: TerrainImportError.self) {
            _ = try await fileLoader.parseCombinedSettings(
                "<Data template=\"cSomethingElse\"><Property name=\"X\" value=\"Y\"/></Data>")
        }
        // Non-XML is rejected too.
        await #expect(throws: TerrainImportError.self) {
            _ = try await fileLoader.parseCombinedSettings("this is not xml at all")
        }
    }

    // MARK: - Portable JSON store (Windows/Linux SwiftData replacement)

    @Test
    func portableTerrainStoreRoundTripsTerrainsAndFolders() async throws {
        let fileLoader = FileLoader()
        let preset = try #require(try await fileLoader.availablePresets().first)
        let pair = try await fileLoader.loadTerrainPair(preset: preset)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nmt-store-\(UUID().uuidString)", isDirectory: true)
        let store = TerrainStore(directory: dir)

        let terrain = StoredTerrain(name: "Round Trip", preset: preset, min: pair.min, max: pair.max, isCustom: true)
        var folder = StoredFolder.empty(name: "Set A")
        folder.updateSlot(0) { $0.link(to: terrain.id) }                                  // linked
        folder.updateSlot(1) { $0.setSnapshot(min: pair.min, max: pair.max, label: "Snap") } // snapshot

        try store.saveTerrains([terrain])
        try store.saveFolders([folder])

        // Reload from disk with a fresh store instance.
        let reloaded = TerrainStore(directory: dir).load()
        #expect(reloaded.terrains.count == 1)
        #expect(reloaded.folders.count == 1)

        let t = try #require(reloaded.terrains.first)
        #expect(t.name == "Round Trip")
        #expect(t.isCustom)
        #expect(t.min.seaLevel == pair.min.seaLevel)
        #expect(t.max.noiseLayers.base.height == pair.max.noiseLayers.base.height)

        let f = try #require(reloaded.folders.first)
        #expect(f.slots.count == TerrainPreset.all.count)
        #expect(f.filledCount == 2)

        let linked = f.orderedSlots[0]
        #expect(linked.isLinked)
        #expect(linked.resolvedMin(in: reloaded.terrains)?.seaLevel == pair.min.seaLevel)
        #expect(linked.displayLabel(in: reloaded.terrains) == "Round Trip")

        let snapshot = f.orderedSlots[1]
        #expect(snapshot.isSnapshot)
        #expect(snapshot.resolvedMax(in: reloaded.terrains)?.noiseLayers.base.height == pair.max.noiseLayers.base.height)
    }

    @Test
    func lockRegionMixRestoresRegionFieldsButKeepsOtherEdits() async throws {
        let fileLoader = FileLoader()
        let preset = try #require(try await fileLoader.availablePresets().first)
        let base = try await fileLoader.loadTerrainPair(preset: preset).min

        // Change one region field and one non-region field on a couple of layers.
        var modified = base
        modified.noiseLayers.base.regionRatio = base.noiseLayers.base.regionRatio + 0.15
        modified.noiseLayers.base.regionGain = base.noiseLayers.base.regionGain + 1.0
        modified.noiseLayers.base.height = base.noiseLayers.base.height + 5      // non-region
        modified.features.river.ratio = base.features.river.ratio + 0.1
        modified.features.river.width = base.features.river.width + 3            // non-region

        let restored = modified.preservingRegionMix(from: base)

        // Region-mixing fields snap back to the base…
        #expect(restored.noiseLayers.base.regionRatio == base.noiseLayers.base.regionRatio)
        #expect(restored.noiseLayers.base.regionGain == base.noiseLayers.base.regionGain)
        #expect(restored.features.river.ratio == base.features.river.ratio)
        // …while everything else keeps the edit.
        #expect(restored.noiseLayers.base.height == modified.noiseLayers.base.height)
        #expect(restored.features.river.width == modified.features.river.width)
    }
}
