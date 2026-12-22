import AppIntents
import SwiftUI
import WidgetKit

struct CarbWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: CarbWidget.Snapshot?
    let state: CarbWidget.State
}

struct CarbWidgetProvider: TimelineProvider {
    func placeholder(in _: Context) -> CarbWidgetEntry {
        CarbWidgetEntry(date: Date(), snapshot: nil, state: CarbWidget.State())
    }

    func getSnapshot(in _: Context, completion: @escaping (CarbWidgetEntry) -> Void) {
        let store = CarbWidget.Store.shared
        completion(CarbWidgetEntry(date: Date(), snapshot: store?.snapshot, state: store?.state ?? CarbWidget.State()))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<CarbWidgetEntry>) -> Void) {
        let store = CarbWidget.Store.shared
        let snapshot = store?.snapshot
        let state = store?.state ?? CarbWidget.State()
        let now = Date()
        let dates = [now] + CarbWidget.changeDates(snapshot: snapshot, state: state, after: now)
        // The app reloads the widget on every new reading; the entries cover everything that changes in between.
        completion(Timeline(
            entries: dates.map { CarbWidgetEntry(date: $0, snapshot: snapshot, state: state) },
            policy: .never
        ))
    }
}

struct CarbWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CarbWidgetEntry

    var body: some View {
        Group {
            if family == .systemSmall { smallGlance } else {
                VStack(spacing: 8) {
                    mediumGlance
                    presets
                    customRow
                }
            }
        }
        .widgetURL(URL(string: "Trio://"))
    }

    // MARK: Glucose

    private var reading: CarbWidget.Reading? { entry.snapshot?.reading }
    private var units: String { entry.snapshot?.units ?? GlucoseUnits.mgdL.rawValue }
    private var isStale: Bool { reading?.isStale(at: entry.date) ?? true }

    private var glucoseColor: Color {
        guard let snapshot = entry.snapshot, let reading, !isStale else { return .secondary }
        // Same bounds as the Live Activity: the dynamic scheme runs from 55 to 220 mg/dL.
        let isDynamic = snapshot.colorScheme == GlucoseColorScheme.dynamicColor.rawValue
        return Color.getDynamicGlucoseColor(
            glucoseValue: Decimal(reading.glucose),
            highGlucoseColorValue: isDynamic ? 220 : snapshot.high,
            lowGlucoseColorValue: isDynamic ? 55 : snapshot.low,
            targetGlucose: snapshot.target,
            glucoseColorScheme: snapshot.colorScheme
        )
    }

    private var glucoseAndTrend: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(reading.map { CarbWidget.glucoseText($0.glucose, units: units) } ?? "--")
            if !isStale, let trend = reading?.trend { Text(trend) }
        }
        .foregroundStyle(glucoseColor)
        .privacySensitive()
    }

    private var delta: some View {
        Text((isStale ? nil : reading.flatMap { CarbWidget.deltaText($0, units: units) }) ?? "--")
            .foregroundStyle(isStale ? .secondary : .primary)
            .privacySensitive()
    }

    @ViewBuilder private var age: some View {
        if let reading {
            let text = CarbWidget.ageText(of: reading.date, at: entry.date)
            if isStale {
                Label("Stale: \(text)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Text(text).foregroundStyle(.secondary)
            }
        } else {
            Text("No recent glucose").foregroundStyle(.secondary)
        }
    }

    private var smallGlance: some View {
        VStack(alignment: .leading, spacing: 4) {
            glucoseAndTrend.font(.system(size: 40, weight: .bold, design: .rounded))
            HStack(spacing: 4) {
                delta
                Text(units).foregroundStyle(.secondary)
            }.font(.subheadline)
            Spacer(minLength: 0)
            age.font(.caption)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var mediumGlance: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            glucoseAndTrend.font(.system(.title, design: .rounded).bold())
            delta.font(.subheadline)
            Text(units).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            age.font(.caption)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    // MARK: Carbs

    private var selection: CarbWidget.Selection? { entry.state.liveSelection(at: entry.date) }
    private var isSaving: Bool { entry.state.isSaving(at: entry.date) }

    private func isAllowed(_ grams: Int) -> Bool {
        CarbWidget.isAllowed(grams, maxCarbs: entry.snapshot?.maxCarbs)
    }

    private var presets: some View {
        HStack(spacing: 6) {
            ForEach(CarbWidget.presets, id: \.self) { grams in
                Button(intent: SelectWidgetCarbsIntent(grams: grams)) {
                    Text("\(grams) g").frame(maxWidth: .infinity)
                }
                .tint(selection?.grams == grams ? .green : .gray)
                .disabled(isSaving || !isAllowed(grams))
            }
        }
        .buttonStyle(.bordered)
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
    }

    private var customRow: some View {
        HStack(spacing: 6) {
            Button(intent: AdjustWidgetCarbsIntent(delta: -CarbWidget.customStep)) { Image(systemName: "minus") }
                .disabled(isSaving || selection == nil)
                .accessibilityLabel(Text("\(CarbWidget.customStep) g less"))
            // Dims from the moment of a tap until the result is drawn.
            status.invalidatableContent().frame(maxWidth: .infinity)
            Button(intent: AdjustWidgetCarbsIntent(delta: CarbWidget.customStep)) { Image(systemName: "plus") }
                .disabled(isSaving || !isAllowed((selection?.grams ?? 0) + CarbWidget.customStep))
                .accessibilityLabel(Text("\(CarbWidget.customStep) g more"))
        }
        .buttonStyle(.bordered)
        .tint(.gray)
    }

    /// One thing at a time: the amount to confirm, a save in progress, or what happened last.
    @ViewBuilder private var status: some View {
        if let selection {
            Button(intent: LogWidgetCarbsIntent(selectionID: selection.id)) {
                Text("Log \(selection.grams) g").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
        } else if let saving = entry.state.saving {
            if isSaving {
                Text("Saving \(saving.grams) g…").font(.subheadline).foregroundStyle(.secondary)
            } else {
                warning(String(localized: "\(saving.grams) g may not be logged. Check Beta before adding it again."))
            }
        } else if let outcome = entry.state.outcome, entry.date.timeIntervalSince(outcome.date) < CarbWidget.outcomeLifetime {
            switch outcome {
            case let .logged(grams, date):
                Label {
                    Text("Logged \(grams) g at \(date.formatted(date: .omitted, time: .shortened))")
                } icon: { Image(systemName: "checkmark.circle.fill") }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.green)
                    .lineLimit(1).minimumScaleFactor(0.7)
            case let .failed(message, _):
                warning(message)
            }
        } else {
            Text("Choose carbs").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func warning(_ message: String) -> some View {
        Text(message).font(.caption.weight(.semibold)).foregroundStyle(.red)
            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
    }
}

struct CarbWidgetConfiguration: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CarbWidget.kind, provider: CarbWidgetProvider()) { entry in
            CarbWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Glucose and carbs")
        .description("Your latest glucose. The medium size also logs carbs in two taps.")
        .supportedFamilies([.systemSmall, .systemMedium])
        // The carb buttons stay on the phone itself: not on a Mac's desktop, not in StandBy.
        .disfavoredLocations([.iPhoneWidgetsOnMac, .standBy], for: [.systemMedium])
    }
}
