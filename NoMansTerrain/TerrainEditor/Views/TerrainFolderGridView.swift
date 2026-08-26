import NoMansTerrainCore
import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
#endif

/// Editor for a ``TerrainSettingsFolder``: a grid of all 31 game terrain slots that can
/// be filled by dragging library terrains in, auto-filling, or converting/saving slots,
/// then exported as a single `voxelgeneratorsettings.MXML`.
struct TerrainFolderGridView: View {
    @Environment(\.modelContext) private var modelContext
    @Bindable var folder: TerrainSettingsFolder
    let catalog: TerrainLimitsCatalog

    private enum FillMode { case random, preset }

    @State private var isWorking = false
    @State private var workMessage = ""
    @State private var errorMessage: String?
    @State private var showError = false
    @State private var exportURLs: [URL] = []
    @State private var showShareSheet = false

    /// The slot currently open in the in-place editor, carrying its already-decoded terrain.
    ///
    /// The decode is deliberately NOT done in the view body: `TerrainSlot.resolvedMin/Max` run a
    /// full `JSONDecoder` pass over the whole multi-kilobyte terrain, and a
    /// `.navigationDestination` content closure is re-evaluated on every body pass of this view —
    /// including the ones triggered by the editor's own autosave writing back to the slot. That
    /// made every keystroke in the pushed editor cost two whole-terrain JSON decodes.
    @State private var editing: EditTarget?
    /// A pending drag-in awaiting the user's Move-vs-Copy choice.
    @State private var pendingAssign: PendingAssign?
    /// Showing the read-only "Compare All" sheet for this folder.
    @State private var showingCompare = false
    @State private var compareStore = CompareColumnStore()
    /// Set when the editor is entered from a Compare All cell: the registry row id whose section
    /// and tab the editor should open on. Cleared on any other way in.
    @State private var revealLayerID: String?

    private struct PendingAssign: Identifiable {
        let order: Int
        let terrainID: PersistentIdentifier
        var id: Int { order }
    }
    private struct EditTarget: Identifiable, Hashable {
        let order: Int
        var id: Int { order }
    }

    /// When on, randomly-filled slots get every layer's LOD pinned to max instead of a
    /// random LOD (low LODs cause major in-game issues). Mirrors the editor's toggle.
    @AppStorage("terrainLockLODMax") private var lockLODMax = false

    /// When on, randomly-filled slots also get a balanced "smart region mix" applied so
    /// every layer gets a good smattering of coverage. Shared with the random-set export.
    @AppStorage("terrainSmartMixOnRandom") private var smartMixOnRandom = false

    private let columns = [GridItem(.adaptive(minimum: 210), spacing: 12)]

    var body: some View {
        // Deliberately NOT a NavigationStack + .navigationDestination. Pushing the editor into
        // a nav stack nested inside the split view's detail column drove AppKit into a
        // per-display-cycle relayout of the whole window. A plain content swap gives the same
        // full-size, resizable editor with a back button and no navigation machinery.
        Group {
            if showingCompare {
                FolderCompareView(
                    folder: folder,
                    store: compareStore,
                    onBack: { showingCompare = false },
                    onOpen: openFromCompare
                )
            } else if let target = editing, let terrain = slot(target.order)?.terrain {
                SlotEditorView(terrain: terrain, catalog: catalog, reveal: revealLayerID)
                    .id("\(target.order)|\(revealLayerID ?? "")")
                    .environment(\.folderCompare, compareContext())
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            Button {
                                if revealLayerID != nil { showingCompare = true }
                                revealLayerID = nil
                                editing = nil
                            } label: {
                                Label("Back", systemImage: "chevron.left")
                            }
                            .help(revealLayerID != nil ? "Back to Compare All" : "Back to \(folder.name)")
                        }
                    }
            } else {
                gridPane
                    .navigationTitle(folder.name)
                    .toolbar { toolbarContent }
            }
        }
        .overlay { if isWorking { TerrainLoadingOverlay(message: workMessage) } }
        .sheet(isPresented: $showShareSheet) {
            TerrainShareSheet(urls: exportURLs)
                .terrainFormPresentationSizing()
        }
        .alert("Export Failed", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Unknown error")
        }
        // Dragging a sidebar terrain onto a slot asks whether to move or copy it.
        .confirmationDialog(
            "Add terrain to this slot",
            isPresented: Binding(get: { pendingAssign != nil }, set: { if !$0 { pendingAssign = nil } }),
            presenting: pendingAssign
        ) { pending in
            Button("Copy Here") { assign(pending, move: false) }
            Button("Move Here") { assign(pending, move: true) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Copy keeps it in the sidebar as a separate terrain. Move removes it from the sidebar so it lives only in this folder. Either way the folder copy and the sidebar copy edit independently.")
        }
        .task { await catalog.loadIfNeeded() }
    }

    private var gridPane: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(folder.orderedSlots) { slot in
                        TerrainSlotCell(
                            slot: slot,
                            onEdit: { beginEditing(slot) },
                            onAssign: { requestAssign($0, to: slot.presetOrder) },
                            onSaveToLibrary: { saveToLibrary(slot) },
                            onClear: { mutate { slot.clear() } }
                        )
                    }
                }
                .padding()
            }
        }
    }

    @ViewBuilder
    private func slotEditor(for target: EditTarget) -> some View {
        if let terrain = slot(target.order)?.terrain {
            SlotEditorView(terrain: terrain, catalog: catalog)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            TextField("Folder Name", text: $folder.name)
                .textFieldStyle(.roundedBorder)
                .writingToolsBehavior(.limited)
                .frame(maxWidth: 280)
                .onChange(of: folder.name) { _, _ in try? modelContext.save() }

            Spacer()

            Text("\(folder.filledCount) of \(TerrainPreset.all.count) slots filled")
                .font(.subheadline)
                .foregroundStyle(folder.allFilled ? .green : .secondary)
        }
        .padding()
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem {
            Button { showingCompare = true } label: {
                Label("Compare All", systemImage: "tablecells")
            }
            .disabled(folder.filledCount == 0)
            .help("Compare every slot's Min and Max files side by side")
        }
        ToolbarItem {
            Menu {
                Button("Fill Empty with Random", systemImage: "dice") { fillEmpty(.random) }
                Button("Fill Empty with Preset", systemImage: "mountain.2") { fillEmpty(.preset) }
                Divider()
                Toggle("Smart region mix", isOn: $smartMixOnRandom)
            } label: {
                Label("Fill Empty", systemImage: "wand.and.stars")
            }
            .disabled(folder.allFilled || isWorking)
        }
        ToolbarItem {
            Button(action: exportFolder) {
                Label("Export…", systemImage: "square.and.arrow.up")
            }
            .help(folder.allFilled ? "Export this set as voxelgeneratorsettings.MXML" : "Fill all 31 slots to export")
            .disabled(!folder.allFilled || isWorking)
        }
    }

    // MARK: - Slot actions

    private func mutate(_ body: () -> Void) {
        body()
        try? modelContext.save()
    }

    /// Snapshot of the folder for the editor's "Add to Compare" checkboxes. Decoding every slot
    /// is expensive, so this is built once per drill-in (and memoised inside the context).
    private func compareContext() -> FolderCompareContext {
        let pairs = folder.orderedSlots.compactMap { slot -> TerrainCompare.SlotPair? in
            guard let terrain = slot.terrain else { return nil }
            return TerrainCompare.SlotPair(name: terrain.name, min: terrain.sendableMin, max: terrain.sendableMax)
        }
        return FolderCompareContext(slots: pairs, store: compareStore)
    }

    /// Double-click in Compare All: open that slot's terrain, on the tab holding the field.
    private func openFromCompare(_ order: Int, _ column: CompareColumn?) {
        guard let slot = slot(order) else { return }
        showingCompare = false
        beginEditing(slot, reveal: column?.layerID)
    }

    private func slot(_ order: Int) -> TerrainSlot? {
        folder.slots.first { $0.presetOrder == order }
    }

    /// A terrain was dragged onto a slot — ask whether to Move or Copy it.
    private func requestAssign(_ item: TerrainDragItem, to order: Int) {
        pendingAssign = PendingAssign(order: order, terrainID: item.terrainID)
    }

    /// Puts the dragged terrain in the slot. "Move" hands the folder the very object (it
    /// leaves the sidebar because the sidebar lists only unowned terrains); "Copy" hands it an
    /// independent duplicate. Either way the folder owns one terrain and the two edit apart.
    private func assign(_ pending: PendingAssign, move: Bool) {
        guard let terrain = modelContext.model(for: pending.terrainID) as? TerrainSetting,
              let slot = slot(pending.order) else { return }
        slot.adopt(move ? terrain : terrain.makeCopy())
        try? modelContext.save()
    }

    /// Opens the in-place slot editor. An empty slot is seeded with the safe-default base so
    /// there is something to edit; a legacy slot is migrated to an owned terrain first.
    ///
    /// Nothing is decoded here — the editor binds to the slot's `TerrainSetting` directly.
    private func beginEditing(_ slot: TerrainSlot, reveal: String? = nil) {
        revealLayerID = reveal
        slot.migrateLegacyStorageIfNeeded()
        if !slot.isFilled {
            guard let gmin = catalog.globalMin, let gmax = catalog.globalMax else { return }
            slot.setSnapshot(min: gmin, max: gmax, label: slot.preset?.displayName ?? "Custom")
        }
        try? modelContext.save()
        guard slot.terrain != nil else { return }
        editing = EditTarget(order: slot.presetOrder)
    }

    /// Copies the slot's terrain into the sidebar library, leaving the folder's own copy alone.
    private func saveToLibrary(_ slot: TerrainSlot) {
        guard let terrain = slot.terrain else { return }
        modelContext.insert(terrain.makeCopy())
        try? modelContext.save()
    }

    private func fillEmpty(_ mode: FillMode) {
        Task { @MainActor in
            await catalog.loadIfNeeded()
            isWorking = true
            workMessage = mode == .random ? "Filling with random terrain…" : "Filling with preset terrain…"
            defer { isWorking = false }

            let all = TerrainPreset.all
            let loader = FileLoader()

            for slot in folder.orderedSlots where !slot.isFilled {
                guard all.indices.contains(slot.presetOrder) else { continue }
                let preset = all[slot.presetOrder]

                switch mode {
                case .random:
                    guard let gmin = catalog.globalMin, let gmax = catalog.globalMax else { continue }
                    var minData = gmin
                    var maxData = gmax
                    TerrainEditorOperations.randomizeRoot(minData: &minData, maxData: &maxData, refMin: gmin, refMax: gmax)
                    if smartMixOnRandom {
                        var rng = SystemRandomNumberGenerator()
                        SmartRegionMix.apply(min: &minData, max: &maxData, using: &rng)
                    }
                    if lockLODMax {
                        minData = minData.applyingMaxLOD()
                        maxData = maxData.applyingMaxLOD()
                    }
                    slot.setSnapshot(min: minData, max: maxData, label: smartMixOnRandom ? "Random Mix" : "Random")
                case .preset:
                    if let pair = try? await loader.loadTerrainPair(preset: preset) {
                        slot.setSnapshot(min: pair.min, max: pair.max, label: preset.displayName)
                    }
                }
            }
            try? modelContext.save()
        }
    }

    // MARK: - Export

    private func exportFolder() {
        let entries = TerrainExportService.folderEntries(folder)
#if os(macOS)
        guard let url = chooseSaveFile(defaultName: TerrainRandomBatch.combinedFileName) else { return }
        isWorking = true
        workMessage = "Exporting…"
        Task {
            defer { isWorking = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try NMSPropertySerializer.writeCombined(entries, to: url)
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
#else
        isWorking = true
        workMessage = "Exporting…"
        Task {
            defer { isWorking = false }
            do {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent(TerrainRandomBatch.combinedFileName)
                try await Task.detached(priority: .userInitiated) {
                    try NMSPropertySerializer.writeCombined(entries, to: url)
                }.value
                exportURLs = [url]
                showShareSheet = true
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
#endif
    }

#if os(macOS)
    private func chooseSaveFile(defaultName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Export Terrain Set"
        panel.message = "Export this folder's 31 slots as a combined settings file."
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = defaultName
        return panel.runModal() == .OK ? panel.url : nil
    }
#endif
}

private struct TerrainSlotCell: View {
    let slot: TerrainSlot
    /// Double-click (or the Edit menu item) opens the slot for in-place editing.
    let onEdit: () -> Void
    /// A terrain was dragged in — parent decides Move vs Copy.
    let onAssign: (TerrainDragItem) -> Void
    let onSaveToLibrary: () -> Void
    let onClear: () -> Void

    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(slot.preset?.displayName ?? "Slot \(slot.presetOrder + 1)")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(slot.isFilled ? Color.accentColor : .secondary)
                Text(slot.isFilled ? slot.displayLabel : "Empty — double-click to edit")
                    .font(.caption)
                    .foregroundStyle(slot.isFilled ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .padding(10)
        .contentShape(Rectangle())
        .background(
            (isTargeted ? Color.accentColor.opacity(0.18) : Color.gray.opacity(0.10)),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    slot.isFilled ? Color.accentColor.opacity(0.4) : Color.secondary.opacity(0.3),
                    style: StrokeStyle(lineWidth: 1, dash: slot.isFilled ? [] : [4])
                )
        }
        // Double-click opens the in-place editor (no need to save it to the sidebar first).
        .onTapGesture(count: 2) { onEdit() }
        .dropDestination(for: TerrainDragItem.self) { items, _ in
            guard let first = items.first else { return false }
            onAssign(first)
            return true
        } isTargeted: { isTargeted = $0 }
        .contextMenu {
            Button("Edit…", systemImage: "pencil", action: onEdit)
            if slot.isFilled {
                Button("Save to Library", systemImage: "tray.and.arrow.down", action: onSaveToLibrary)
                Button("Clear Slot", systemImage: "xmark.circle", role: .destructive, action: onClear)
            }
        }
        .help("Double-click to edit this slot")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(slot.preset?.displayName ?? "Slot"): \(slot.displayLabel)")
        .accessibilityAddTraits(.isButton)
    }

    private var icon: String {
        if slot.isFilled { return "mountain.2.fill" }
        return "plus.circle.dashed"
    }
}

/// The in-place editor for a folder slot. Pushed into the folder's navigation stack, so it is a
/// standard full-size, resizable editor with a back button.
///
/// It is bound to the slot's single `TerrainSetting` and uses the ordinary `existingSetting`
/// autosave path, exactly as the sidebar editor does. Nothing here touches the folder, so a
/// keystroke no longer invalidates 31 slots.
private struct SlotEditorView: View {
    let terrain: TerrainSetting
    let catalog: TerrainLimitsCatalog
    /// Registry row id to open on, when entered from a Compare All cell.
    let reveal: String?
    @State private var session: TerrainEditorSession

    init(terrain: TerrainSetting, catalog: TerrainLimitsCatalog, reveal: String? = nil) {
        self.terrain = terrain
        self.catalog = catalog
        self.reveal = reveal
        _session = State(initialValue: TerrainEditorSession.fromSetting(terrain))
    }

    var body: some View {
        TerrainEditorDetailView(
            session: session,
            catalog: catalog,
            existingSetting: terrain,
            reveal: reveal
        )
    }
}
