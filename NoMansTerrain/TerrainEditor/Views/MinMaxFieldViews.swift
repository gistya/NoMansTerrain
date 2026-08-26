import NoMansTerrainCore
import SwiftUI

/// Optional "apply to everything vs. just this section" choice for a `SectionActionBar`
/// (used by the General tab, where Set Min/Max can either touch only the document scalars
/// or cascade to every layer).
struct SectionScopeChoice<Value> {
    let allLabel: String
    let thisLabel: String
    let applyAllMin: (inout Value) -> Void
    let applyAllMax: (inout Value) -> Void
}

struct SectionActionBar<Value: ActivePreserving & MaxLODApplying & RegionMixPreserving>: View {
    @Binding var minValue: Value
    @Binding var maxValue: Value
    let applyGlobalMin: (inout Value) -> Void
    let applyGlobalMax: (inout Value) -> Void
    let randomize: (inout Value, inout Value) -> Void
    /// When provided, Set Min/Max first asks whether to apply to all values or just this section.
    var scope: SectionScopeChoice<Value>? = nil

    /// When on, Set Min/Max and Randomize leave each layer's `active` flag untouched.
    @AppStorage("terrainLockActive") private var lockActive = false
    /// When on, Set Min/Max and Randomize keep every `maximumLOD` pinned to its maximum.
    @AppStorage("terrainLockLODMax") private var lockLODMax = false
    /// When on, Set Min/Max and Randomize preserve every layer's region-mixing fields
    /// (coverage / patch size / edge / height offset) so the region mix survives the change.
    @AppStorage("terrainLockRegionMix") private var lockRegionMix = false

    @State private var promptMin = false
    @State private var promptMax = false

    var body: some View {
        HStack {
            Button("Lowest Mins", systemImage: "arrow.down.to.line") {
                if scope != nil { promptMin = true } else { applyPreservingActive($minValue, applyGlobalMin) }
            }
            Button("Highest Maxes", systemImage: "arrow.up.to.line") {
                if scope != nil { promptMax = true } else { applyPreservingActive($maxValue, applyGlobalMax) }
            }
            Button("Randomize", systemImage: "dice") {
                let prevMin = minValue
                let prevMax = maxValue
                mutatePair($minValue, $maxValue, randomize)
                if lockActive {
                    minValue = minValue.preservingActive(from: prevMin)
                    maxValue = maxValue.preservingActive(from: prevMax)
                }
                if lockRegionMix {
                    minValue = minValue.preservingRegionMix(from: prevMin)
                    maxValue = maxValue.preservingRegionMix(from: prevMax)
                }
                if lockLODMax {
                    minValue = minValue.applyingMaxLOD()
                    maxValue = maxValue.applyingMaxLOD()
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
        .confirmationDialog("Lowest Mins", isPresented: $promptMin, titleVisibility: .visible) {
            if let scope {
                Button(scope.allLabel) { applyPreservingActive($minValue, scope.applyAllMin) }
                Button(scope.thisLabel) { applyPreservingActive($minValue, applyGlobalMin) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Do you want to min/max all values, or just the values in the General tab?")
        }
        .confirmationDialog("Highest Maxes", isPresented: $promptMax, titleVisibility: .visible) {
            if let scope {
                Button(scope.allLabel) { applyPreservingActive($maxValue, scope.applyAllMax) }
                Button(scope.thisLabel) { applyPreservingActive($maxValue, applyGlobalMax) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Do you want to min/max all values, or just the values in the General tab?")
        }
    }

    private func applyPreservingActive(_ binding: Binding<Value>, _ op: (inout Value) -> Void) {
        let previous = binding.wrappedValue
        mutateValue(binding, op)
        if lockActive {
            binding.wrappedValue = binding.wrappedValue.preservingActive(from: previous)
        }
        if lockRegionMix {
            binding.wrappedValue = binding.wrappedValue.preservingRegionMix(from: previous)
        }
        if lockLODMax {
            binding.wrappedValue = binding.wrappedValue.applyingMaxLOD()
        }
    }
}

/// A numeric text field that edits a **local string** and only writes back to the model
/// on Return or focus-loss. Typing never mutates the (observed) model, so it never bumps
/// the edit revision, never schedules an autosave, and — because the displayed text is
/// `@State` — an unrelated re-render (autosave status, a sibling slider) can't reformat
/// and clobber what you're in the middle of typing. When the field isn't focused it
/// mirrors external changes (Set Min/Max, Randomize, tab switches) from `value`.
private struct CommittingNumberField<Value: Equatable>: View {
    let title: String
    let value: Value
    let format: (Value) -> String
    let parse: (String) -> Value?
    let onCommit: (Value) -> Void

    @State private var text = ""
    @State private var initialized = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.roundedBorder)
            .writingToolsBehavior(.disabled)
            .focused($focused)
            .onAppear {
                if !initialized {
                    text = format(value)
                    initialized = true
                }
            }
            .onChange(of: value) { _, newValue in
                // Don't overwrite what the user is actively typing; only reflect
                // external mutations while the field is idle.
                if !focused { text = format(newValue) }
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .onSubmit { commit() }
    }

    private func commit() {
        if let parsed = parse(text.trimmingCharacters(in: .whitespaces)) {
            onCommit(parsed)
            text = format(parsed)
        } else {
            text = format(value)
        }
    }
}

/// Min/max double editor.
///
/// Sliders show the **model value directly** except while actively dragging, when they
/// switch to a transient local value and only write back to the (potentially huge,
/// `@Observable`) model on release. That keeps a drag from copying the entire terrain
/// struct every frame, while still reflecting external changes (Lowest/Highest buttons,
/// randomize, tab switches) immediately. Text fields commit on return/focus-loss.
struct MinMaxDoubleField: View {
    let label: String
    /// `TerrainSpreadsheet` column id for this field, enabling "Add to Compare" when the
    /// terrain is being edited inside a folder. nil ⇒ the field can't be compared.
    var compare: String? = nil
    @Binding var minValue: Double
    @Binding var maxValue: Double
    let range: ClosedRange<Double>

    /// Non-nil only while that column's slider is being dragged.
    @State private var dragMin: Double?
    @State private var dragMax: Double?

    /// Display range widened to include the current values so a value loaded from
    /// disk outside the documented range is never silently clamped.
    private var effectiveRange: ClosedRange<Double> {
        let lo = Swift.min(range.lowerBound, minValue, maxValue)
        let hi = Swift.max(range.upperBound, minValue, maxValue)
        return lo < hi ? lo...hi : lo...(lo + 1)
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(label)
                    .font(.subheadline.weight(.medium))
                
                Spacer()

                if let compare { AddToCompareToggle(fieldID: compare) }
            }

            HStack {
                valueColumn(title: "Min File", isMinColumn: true)
                valueColumn(title: "Max File", isMinColumn: false)
            }

            HStack(spacing: 8) {
                Text("Valid: \(range.lowerBound, format: .number.precision(.fractionLength(2))) – \(range.upperBound, format: .number.precision(.fractionLength(2)))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                // Shown when a value has been pushed past the documented safe range (e.g. from
                // the Spreadsheet tab); snaps both back inside it.
                if isOutOfSafeRange {
                    Button("Reset to safe range") { resetToSafeRange() }
                        .font(.caption2)
                        .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), min \(minValue), max \(maxValue)")
    }

    private var isOutOfSafeRange: Bool {
        minValue < range.lowerBound || maxValue > range.upperBound
            || minValue > range.upperBound || maxValue < range.lowerBound
    }

    private func resetToSafeRange() {
        minValue = Swift.min(Swift.max(minValue, range.lowerBound), range.upperBound)
        maxValue = Swift.min(Swift.max(maxValue, range.lowerBound), range.upperBound)
        if minValue > maxValue { maxValue = minValue }
    }

    @ViewBuilder
    private func valueColumn(title: String, isMinColumn: Bool) -> some View {
        VStack(alignment: .leading) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(
                value: sliderBinding(isMinColumn: isMinColumn),
                in: effectiveRange,
                onEditingChanged: { editing in
                    if editing {
                        if isMinColumn { dragMin = minValue } else { dragMax = maxValue }
                    } else {
                        if isMinColumn {
                            if let v = dragMin { setMin(v) }
                            dragMin = nil
                        } else {
                            if let v = dragMax { setMax(v) }
                            dragMax = nil
                        }
                    }
                }
            )
            CommittingNumberField(
                title: title,
                value: isMinColumn ? minValue : maxValue,
                format: { $0.formatted(.number.grouping(.never).precision(.fractionLength(3))) },
                parse: { Double($0) },
                onCommit: { isMinColumn ? setMin($0) : setMax($0) }
            )
        }
        .frame(maxWidth: .infinity)
    }

    /// While dragging, reflects the transient local value; otherwise the model value
    /// (so external mutations show up immediately).
    private func sliderBinding(isMinColumn: Bool) -> Binding<Double> {
        Binding(
            get: { isMinColumn ? (dragMin ?? minValue) : (dragMax ?? maxValue) },
            set: { newValue in
                if isMinColumn { dragMin = newValue } else { dragMax = newValue }
            }
        )
    }

    private func setMin(_ value: Double) {
        minValue = value
        if value > maxValue { maxValue = value }
    }

    private func setMax(_ value: Double) {
        maxValue = value
        if value < minValue { minValue = value }
    }
}

struct MinMaxIntField: View {
    let label: String
    /// `TerrainSpreadsheet` column id for this field, enabling "Add to Compare" when the
    /// terrain is being edited inside a folder. nil ⇒ the field can't be compared.
    var compare: String? = nil
    @Binding var minValue: Int
    @Binding var maxValue: Int
    let range: ClosedRange<Int>

    /// Range used for the stepper/clamp. The incoming range can collapse to a single
    /// value (`n...n`) when the aggregated min/max are equal, which leaves a Stepper
    /// permanently disabled. Widen it (and include current values) so the control is
    /// always usable and never silently clamps a loaded value.
    private var effectiveRange: ClosedRange<Int> {
        let lo = Swift.min(range.lowerBound, range.upperBound, minValue, maxValue)
        let hi = Swift.max(range.lowerBound, range.upperBound, minValue, maxValue)
        return lo == hi ? lo...(hi + 1) : lo...hi
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(label)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let compare { AddToCompareToggle(fieldID: compare) }
            }

            HStack {
                intColumn(title: "Min File", value: $minValue, isMinColumn: true)
                intColumn(title: "Max File", value: $maxValue, isMinColumn: false)
            }

            HStack(spacing: 8) {
                Text("Valid: \(range.lowerBound) – \(range.upperBound)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if isOutOfSafeRange {
                    Button("Reset to safe range") { resetToSafeRange() }
                        .font(.caption2)
                        .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), min \(minValue), max \(maxValue)")
    }

    private var isOutOfSafeRange: Bool {
        minValue < range.lowerBound || maxValue > range.upperBound
            || minValue > range.upperBound || maxValue < range.lowerBound
    }

    private func resetToSafeRange() {
        minValue = Swift.min(Swift.max(minValue, range.lowerBound), range.upperBound)
        maxValue = Swift.min(Swift.max(maxValue, range.lowerBound), range.upperBound)
        if minValue > maxValue { maxValue = minValue }
    }

    @ViewBuilder
    private func intColumn(title: String, value: Binding<Int>, isMinColumn: Bool) -> some View {
        let bound = Binding(
            get: { value.wrappedValue },
            set: { newValue in
                let clamped = min(max(newValue, effectiveRange.lowerBound), effectiveRange.upperBound)
                value.wrappedValue = clamped
                if isMinColumn, clamped > maxValue { maxValue = clamped }
                if !isMinColumn, clamped < minValue { minValue = clamped }
            }
        )

        VStack(alignment: .leading) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                CommittingNumberField(
                    title: title,
                    value: value.wrappedValue,
                    format: { $0.formatted(.number.grouping(.never)) },
                    parse: { Int($0) },
                    onCommit: { bound.wrappedValue = $0 }
                )
                .frame(maxWidth: .infinity)
#if os(iOS)
                .keyboardType(.numbersAndPunctuation)
#endif
                Stepper(value: bound, in: effectiveRange) {
                    EmptyView()
                }
                .labelsHidden()
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct MinMaxBoolField: View {
    let label: String
    /// `TerrainSpreadsheet` column id for this field, enabling "Add to Compare" when the
    /// terrain is being edited inside a folder. nil ⇒ the field can't be compared.
    var compare: String? = nil
    @Binding var minValue: Bool
    @Binding var maxValue: Bool

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(label)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let compare { AddToCompareToggle(fieldID: compare) }
            }
            HStack {
                Toggle("Min File", isOn: Binding(
                    get: { minValue },
                    set: { newValue in
                        minValue = newValue
                        if newValue, !maxValue { maxValue = true }
                    }
                ))
                Toggle("Max File", isOn: Binding(
                    get: { maxValue },
                    set: { newValue in
                        maxValue = newValue
                        if !newValue, minValue { minValue = false }
                    }
                ))
            }
        }
        .padding(.vertical, 4)
    }
}

struct MinMaxEnumField<T: Hashable & CaseIterable & RawRepresentable>: View
where T.RawValue == String, T.AllCases: RandomAccessCollection {
    let label: String
    /// `TerrainSpreadsheet` column id for this field, enabling "Add to Compare" when the
    /// terrain is being edited inside a folder. nil ⇒ the field can't be compared.
    var compare: String? = nil
    @Binding var minValue: T
    @Binding var maxValue: T

    var body: some View {
        MinMaxEnumPicker(
            label: label,
            compare: compare,
            minValue: $minValue,
            maxValue: $maxValue,
            options: TerrainEnumOptions.sortedCases()
        )
    }
}

struct MinMaxEnumPicker<T: Hashable & CaseIterable & RawRepresentable>: View where T.RawValue == String, T.AllCases: RandomAccessCollection {
    let label: String
    var compare: String? = nil
    @Binding var minValue: T
    @Binding var maxValue: T
    let options: [T]

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(label)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let compare { AddToCompareToggle(fieldID: compare) }
            }
            HStack {
                Picker("Min File", selection: Binding(
                    get: { minValue },
                    set: { newValue in
                        minValue = newValue
                        if index(of: newValue) > index(of: maxValue) { maxValue = newValue }
                    }
                )) {
                    ForEach(options, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.menu)
                Picker("Max File", selection: Binding(
                    get: { maxValue },
                    set: { newValue in
                        maxValue = newValue
                        if index(of: newValue) < index(of: minValue) { minValue = newValue }
                    }
                )) {
                    ForEach(options, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.menu)
            }
        }
        .padding(.vertical, 4)
    }

    /// Position of a case within the displayed option order, used so the min/max
    /// coupling reflects the picker's order rather than alphabetical rawValue order.
    private func index(of value: T) -> Int {
        options.firstIndex(of: value) ?? 0
    }
}

struct MinMaxSeedField: View {
    let label: String
    /// `TerrainSpreadsheet` column id for this field, enabling "Add to Compare" when the
    /// terrain is being edited inside a folder. nil ⇒ the field can't be compared.
    var compare: String? = nil
    @Binding var minSeed: BaseSeed
    @Binding var maxSeed: BaseSeed

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(label)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let compare { AddToCompareToggle(fieldID: compare) }
            }
            HStack {
                seedColumn(title: "Min File", seed: $minSeed, other: maxSeed, isMinColumn: true)
                seedColumn(title: "Max File", seed: $maxSeed, other: minSeed, isMinColumn: false)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func seedColumn(title: String, seed: Binding<BaseSeed>, other: BaseSeed, isMinColumn: Bool) -> some View {
        VStack(alignment: .leading) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Use NONE", isOn: Binding(
                get: { seed.wrappedValue.seed == nil },
                set: { useNone in
                    if useNone {
                        seed.wrappedValue = BaseSeed(seed: nil)
                    } else {
                        seed.wrappedValue = BaseSeed(seed: other.seed ?? 0)
                    }
                }
            ))
            if seed.wrappedValue.seed != nil {
                CommittingNumberField(
                    title: "Seed",
                    value: seed.wrappedValue.seed ?? 0,
                    format: { $0.formatted(.number.grouping(.never)) },
                    parse: { Int($0) },
                    onCommit: { newValue in
                        seed.wrappedValue = BaseSeed(seed: newValue)
                        if isMinColumn, let otherSeed = other.seed, newValue > otherSeed {
                            maxSeed = BaseSeed(seed: newValue)
                        }
                        if !isMinColumn, let otherSeed = other.seed, newValue < otherSeed {
                            minSeed = BaseSeed(seed: newValue)
                        }
                    }
                )
            }
        }
        .frame(maxWidth: .infinity)
    }
}
