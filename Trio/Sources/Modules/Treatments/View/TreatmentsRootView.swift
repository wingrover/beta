import Charts
import CoreData
import LoopKitUI
import SwiftUI
import Swinject

extension Treatments {
    struct RootView: BaseView {
        enum EntryField {
            case carbs
            case fat
            case protein
            case bolus
        }

        /// The field the keypad types into.
        @State private var activeField: EntryField = .carbs
        /// What has been typed into that field, such as "2." or "2.0". Nil until the first key.
        @State private var typedText: String?

        let resolver: Resolver

        @State var state = StateModel()

        @State private var showPresetSheet = false
        @State private var calculatorDetent = PresentationDetent.large
        @State private var pushed: Bool = false
        @State private var showFatProteinOrderBanner = false

        private enum Config {
            static let dividerHeight: CGFloat = 2
            static let spacing: CGFloat = 3

            // Small enough that the whole screen shows above the keypad.
            static let rowHeight: CGFloat = 38
            static let rowInsets = EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16)
            static let sectionGap: CGFloat = 8
            static var keyHeight: CGFloat { UIScreen.main.bounds.height < 750 ? 42 : 54 }
        }

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        private var formatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 2
            formatter.maximumFractionDigits = 3
            return formatter
        }

        private var bolusProgressFormatter: NumberFormatter {
            let fractionDigits: Int = switch state.settingsManager.preferences.bolusIncrement {
            case 0.1: 1
            case 0.025: 3
            default: 2
            }

            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.minimum = 0
            formatter.maximumFractionDigits = fractionDigits
            formatter.minimumFractionDigits = fractionDigits
            formatter.allowsFloats = true
            formatter.roundingIncrement = Double(state.settingsManager.preferences.bolusIncrement) as NSNumber
            return formatter
        }

        private var gluoseFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            if state.units == .mmolL {
                formatter.maximumIntegerDigits = 2
                formatter.maximumFractionDigits = 1
            } else {
                formatter.maximumIntegerDigits = 3
                formatter.maximumFractionDigits = 0
            }
            return formatter
        }

        private var fractionDigits: Int {
            if state.units == .mmolL {
                return 1
            } else { return 0 }
        }

        // MARK: - Fields and keypad

        private func value(of field: EntryField) -> Decimal {
            switch field {
            case .carbs: return state.carbs
            case .fat: return state.fat
            case .protein: return state.protein
            case .bolus: return state.amount
            }
        }

        /// Always the amount that will be used. The typed text is shown only while it means the same amount.
        private func displayText(of field: EntryField) -> String {
            let amount = value(of: field)
            if field == activeField, let typedText, !typedText.isEmpty, Keypad.value(of: typedText) == amount {
                return typedText.replacingOccurrences(of: ".", with: decimalSeparator)
            }
            return amount.formatted()
        }

        private var decimalSeparator: String { Locale.current.decimalSeparator ?? "." }

        private func select(_ field: EntryField) {
            // Puts the note's keyboard away, which otherwise covers the keypad.
            UIApplication.shared.endEditing()
            activeField = field
            typedText = nil
        }

        private func press(_ key: Keypad.Key) {
            guard !state.isSubmitting else { return }

            let field = activeField
            let current = Keypad.startingText(
                typed: typedText, value: value(of: field), isOwnEntry: field != .bolus || state.userEditedBolus
            )
            guard let text = Keypad.press(key, after: current, in: field == .bolus ? .units : .grams) else { return }

            typedText = text
            let newValue = Keypad.value(of: text)
            switch field {
            case .carbs: state.carbs = newValue
            case .fat: state.fat = newValue
            case .protein: state.protein = newValue
            case .bolus:
                state.userTypedBolus()
                state.bolusFieldChanged(to: newValue)
            }
            AccessibilityNotification.Announcement(displayText(of: field)).post()
        }

        private func entry(_ name: LocalizedStringKey, _ field: EntryField, unit: String) -> some View {
            Button { select(field) } label: {
                HStack {
                    Text(name)
                    Spacer()
                    entryAmount(field, unit: unit)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(field == activeField ? .isSelected : [])
        }

        private func entryAmount(_ field: EntryField, unit: String) -> some View {
            HStack {
                Text(displayText(of: field))
                    .monospacedDigit()
                    .foregroundStyle(field == .bolus && colorScheme == .light ? Color.blue : .primary)
                    .frame(minWidth: 36, alignment: .trailing)
                    .overlay(alignment: .bottom) {
                        if field == activeField {
                            Capsule().fill(Color.blue).frame(height: 2).offset(y: 3)
                        }
                    }
                Text(unit).foregroundStyle(.secondary)
            }
        }

        private func gramsEntry(_ name: LocalizedStringKey, _ field: EntryField) -> some View {
            entry(name, field, unit: String(localized: "g", comment: "Units for carbs"))
        }

        private var bolusEntry: some View {
            HStack {
                Text("Bolus")
                Button { state.showInfo.toggle() } label: { Image(systemName: "info.circle") }
                    .foregroundStyle(.blue)
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel(Text("About the recommendation"))

                if showsRecommendation { recommendationButton }

                Button { select(.bolus) } label: {
                    HStack {
                        Spacer()
                        entryAmount(.bolus, unit: String(localized: "U", comment: "Units for bolus amount"))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Bolus"))
                .accessibilityValue(
                    Text(displayText(of: .bolus) + " " + String(localized: "units", comment: "Insulin units, spoken"))
                )
                .accessibilityAddTraits(activeField == .bolus ? .isSelected : [])
            }
            .onChange(of: state.amount) {
                // A filled-in dose comes with its own forecast.
                guard !state.isFollowingBolus else { return }
                Task {
                    await state.updateForecasts()
                }
            }
        }

        private var keypad: some View {
            VStack(spacing: 6) {
                // Never in the list above: there they could be scrolled out of sight with Enter still live.
                if let notice = state.notice {
                    Text(notice.text)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !bolusWarning.warningMessage.isEmpty {
                    Text(bolusWarning.warningMessage)
                        .font(.subheadline.bold())
                        .foregroundStyle(bolusWarning.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                    HStack(spacing: 6) {
                        ForEach(row, id: \.self) { digit in
                            keypadKey(.digit(digit)) { Text(verbatim: "\(digit)") }
                        }
                    }
                }
                HStack(spacing: 6) {
                    keypadKey(.decimal) { Text(verbatim: decimalSeparator) }
                        .disabled(activeField != .bolus)
                        .opacity(activeField == .bolus ? 1 : 0.4)
                        .accessibilityLabel(Text("Decimal point"))
                    keypadKey(.digit(0)) { Text(verbatim: "0") }
                    keypadKey(.delete) { Image(systemName: "delete.left") }
                        .accessibilityLabel(Text("Delete"))
                }

                // Kept apart from the numbers, so it isn't hit while typing.
                enterKey.padding(.top, 8)
            }
            .padding(6)
            .background(.ultraThinMaterial)
        }

        private func keypadKey(_ key: Keypad.Key, @ViewBuilder label: () -> some View) -> some View {
            Button { press(key) } label: {
                label()
                    .font(.title2)
                    .frame(maxWidth: .infinity)
                    .frame(height: Config.keyHeight)
                    .background(Color.chart, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(KeypadButtonStyle())
            .disabled(state.isSubmitting)
        }

        /// Current glucose and trend, then the insulin and carbs still active at the last loop.
        private var statusBar: some View {
            // Redrawn as time passes, so figures that have gone old don't keep looking current.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let isLoopOld = state.determination.isEmpty ||
                    context.date.timeIntervalSince(state.lastLoopDate ?? .distantPast) > BolusOffer.maxLoopAge

                HStack {
                    glucoseAndTrend(now: context.date)
                    Spacer()
                    activeAmount("IOB", state.iob, unit: String(localized: "U", comment: "Insulin unit"), isOld: isLoopOld)
                    Spacer()
                    activeAmount(
                        "COB",
                        Decimal(state.cob),
                        unit: String(localized: "g", comment: "Units for carbs"),
                        isOld: isLoopOld
                    )
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
        }

        @ViewBuilder private func glucoseAndTrend(now: Date) -> some View {
            if let latest = state.latestGlucose, let date = latest.date {
                let glucose = Int(latest.glucose)
                let isFresh = QuickMeal.isGlucoseFresh(date, now: now)

                HStack(spacing: 6) {
                    Text(state.units == .mgdL ? glucose.description : glucose.formattedAsMmolL)
                        .font(.title2.bold())
                        .foregroundStyle(isFresh ? glucoseColor(Decimal(glucose)) : .secondary)
                        .accessibilityLabel(Text("Glucose"))
                        .accessibilityValue(Text(state.units == .mgdL ? glucose.description : glucose.formattedAsMmolL))
                    if isFresh {
                        Text(latest.directionEnum?.symbol ?? "").font(.title3.bold())
                    } else {
                        Text("\(max(0, Int(now.timeIntervalSince(date) / 60))) min ago").font(.footnote).foregroundStyle(.orange)
                    }
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("--").font(.title2.bold()).foregroundStyle(.secondary).accessibilityLabel(Text("No glucose"))
            }
        }

        /// The same colours as the glucose on the home screen.
        private func glucoseColor(_ glucose: Decimal) -> Color {
            guard glucose <= state.lowGlucose || glucose >= state.highGlucose else { return .primary }
            let isDynamic = state.glucoseColorScheme == .dynamicColor
            return Trio.getDynamicGlucoseColor(
                glucoseValue: glucose,
                highGlucoseColorValue: isDynamic ? 220 : state.highGlucose,
                lowGlucoseColorValue: isDynamic ? 55 : state.lowGlucose,
                targetGlucose: state.currentBGTarget,
                glucoseColorScheme: state.glucoseColorScheme
            )
        }

        /// Shows "--" when the last loop is missing or too old for the figure to be trusted.
        private func activeAmount(_ name: LocalizedStringKey, _ amount: Decimal, unit: String, isOld: Bool) -> some View {
            HStack(spacing: 4) {
                Text(name).font(.footnote).foregroundStyle(.secondary)
                Text(isOld ? "--" : amount.formatted(.number.precision(.fractionLength(0 ... 2))) + " " + unit)
                    .fontWeight(.semibold)
            }
            .accessibilityElement(children: .combine)
        }

        private var noteAndTime: some View {
            HStack {
                Image(systemName: "square.and.pencil")
                TextFieldWithToolBarString(
                    text: $state.note,
                    placeholder: String(localized: "Note..."),
                    textAlignment: .left,
                    maxLength: 25
                )

                Image(systemName: "clock")
                if !pushed {
                    Button {
                        pushed = true
                    } label: { Text("Now") }.buttonStyle(.borderless).foregroundColor(.secondary)
                } else {
                    Button { state.date = state.date.addingTimeInterval(-15.minutes.timeInterval) }
                    label: { Image(systemName: "minus.circle") }.tint(.blue).buttonStyle(.borderless)
                        .accessibilityLabel(Text("15 minutes earlier"))

                    DatePicker(
                        "Time",
                        selection: $state.date,
                        displayedComponents: [.hourAndMinute]
                    ).controlSize(.mini)
                        .labelsHidden()
                    Button {
                        state.date = state.date.addingTimeInterval(15.minutes.timeInterval)
                    }
                    label: { Image(systemName: "plus.circle") }.tint(.blue).buttonStyle(.borderless)
                        .accessibilityLabel(Text("15 minutes later"))
                }
            }
        }

        /// The bolus field already shows Beta's dose while it follows it, so the dose is only repeated when they differ.
        private var showsRecommendation: Bool {
            state.amount != state.insulinCalculated || state.userEditedBolus
        }

        private var recommendationButton: some View {
            Button {
                state.useRecommendation()
            } label: {
                Text("Use \(formatter.string(from: Double(state.insulinCalculated) as NSNumber) ?? "") U")
            }
            .disabled(!state.isDoseReady || state.insulinCalculated == 0)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel(Text(
                "Use recommended bolus, "
                    + (formatter.string(from: Double(state.insulinCalculated) as NSNumber) ?? "")
                    + " " + String(localized: "units", comment: "Insulin units, spoken")
            ))
            .accessibilityHint(Text("Copies the recommended amount into the bolus field"))
        }

        var body: some View {
            ZStack(alignment: .center) {
                VStack(spacing: 0) {
                    List {
                        Section {
                            statusBar
                        }
                        .listRowInsets(Config.rowInsets)
                        .listRowBackground(Color.chart)

                        Section {
                            gramsEntry("Carbs", .carbs)

                            if state.useFPUconversion {
                                HStack {
                                    gramsEntry("Fat", .fat)
                                    Divider()
                                    gramsEntry("Protein", .protein)
                                }

                                if showFatProteinOrderBanner {
                                    HStack {
                                        Image(systemName: "arrow.left.arrow.right")
                                        Text("The order of Fat and Protein inputs has changed.").font(.callout)
                                        Spacer()
                                        Button {
                                            PropertyPersistentFlags.shared.hasSeenFatProteinOrderChange = true
                                            withAnimation { showFatProteinOrderBanner = false }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(Text("Dismiss"))
                                    }
                                    .listRowBackground(Color.orange.opacity(0.75))
                                    .transition(.opacity)
                                }
                            }

                            noteAndTime
                        }
                        .listRowInsets(Config.rowInsets)
                        .listRowBackground(Color.chart)
                        .disabled(state.isSubmitting)

                        Section {
                            if state.fattyMeals || state.sweetMeals {
                                HStack(spacing: 10) {
                                    if state.fattyMeals {
                                        Toggle(isOn: $state.useFattyMealCorrectionFactor) {
                                            Text("Reduced Bolus")
                                        }
                                        .toggleStyle(RadioButtonToggleStyle())
                                        .font(.footnote)
                                        .onChange(of: state.useFattyMealCorrectionFactor) {
                                            if state.useFattyMealCorrectionFactor {
                                                state.useSuperBolus = false
                                            }
                                        }
                                    }
                                    if state.sweetMeals {
                                        Toggle(isOn: $state.useSuperBolus) {
                                            Text("Super Bolus")
                                        }
                                        .toggleStyle(RadioButtonToggleStyle())
                                        .font(.footnote)
                                        .onChange(of: state.useSuperBolus) {
                                            if state.useSuperBolus {
                                                state.useFattyMealCorrectionFactor = false
                                            }
                                        }
                                    }
                                }
                            }

                            bolusEntry

                            HStack {
                                Text("External Insulin")
                                Spacer()
                                Toggle("", isOn: $state.externalInsulin).toggleStyle(CheckboxToggleStyle())
                            }
                        }
                        .listRowInsets(Config.rowInsets)
                        .listRowBackground(Color.chart)
                        .disabled(state.isSubmitting)
                    }
                    .listSectionSpacing(Config.sectionGap)
                    .contentMargins(.vertical, Config.sectionGap, for: .scrollContent)
                    .environment(\.defaultMinListRowHeight, Config.rowHeight)

                    keypad
                }
                .blur(radius: state.isAwaitingDeterminationResult ? 5 : 0)

                if state.isAwaitingDeterminationResult {
                    CustomProgressView(text: progressText.displayName)
                }
            }
            .padding(.top)
            .ignoresSafeArea(edges: .top)
            // The note's keyboard slides over the keypad instead of pushing it up.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .scrollContentBackground(.hidden).background(appState.trioBackgroundColor(for: colorScheme))
            .blur(radius: state.showInfo ? 3 : 0)
            .navigationTitle("Treatments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(content: {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        state.hideModal()
                    } label: {
                        Text("Close")
                    }
                }
                if state.displayPresets {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: {
                            showPresetSheet = true
                        }, label: {
                            HStack {
                                Text("Presets")
                                Image(systemName: "plus")
                            }
                        })
                            .disabled(state.isSubmitting)
                    }
                }
            })
            .onAppear {
                configureView {
                    state.isActive = true
                    if PropertyPersistentFlags.shared.hasSeenFatProteinOrderChange != true {
                        showFatProteinOrderBanner = true
                    }
                }
            }
            .onDisappear {
                state.isActive = false
                state.addButtonPressed = false

                // Cancel all Combine subscriptions and unregister State from broadcaster
                state.cleanupTreatmentState()
            }
            .sheet(isPresented: $state.showInfo) {
                PopupView(state: state)
            }
            .sheet(isPresented: $showPresetSheet, onDismiss: {
                showPresetSheet = false
            }) {
                MealPresetView(state: state)
            }
            .alert("Error while processing Treatment", isPresented: $state.showDeterminationFailureAlert) {
                Button("OK", role: .cancel) {
                    state.hideModal()
                }
            } message: {
                Text("\(state.determinationFailureMessage)")
            }
        }

        var progressText: ProgressText {
            switch (state.amount > 0, state.carbs > 0) {
            case (true, true):
                return .updatingIOBandCOB
            case (false, true):
                return .updatingCOB
            case (true, false):
                return .updatingIOB
            default:
                return .updatingTreatments
            }
        }

        @State private var showConfirmDialogForBolusing = false
        /// The dose the confirm dialog asks about. The bolus field may move on behind it.
        @State private var bolusToConfirm: Decimal = 0

        private var bolusWarning: (shouldConfirm: Bool, warningMessage: String, color: Color) {
            let isGlucoseVeryLow = state.currentBG < 54
            let isForecastVeryLow = state.minPredBG < 54

            // Only warn when enacting a bolus via pump
            guard !state.externalInsulin, state.amount > 0 else {
                return (false, "", .primary)
            }

            let warningMessage = isGlucoseVeryLow ? String(localized: "Glucose is very low.") :
                isForecastVeryLow ? String(localized: "Glucose forecast is very low.") :
                ""

            let warningColor: Color = isGlucoseVeryLow ? .red : colorScheme == .dark ? .orange : .accentColor

            let shouldConfirm = state.confirmBolus && (isGlucoseVeryLow || isForecastVeryLow)

            return (shouldConfirm, warningMessage, warningColor)
        }

        /// The keypad's Enter: it says what it will do, and becomes the progress card while the bolus is given.
        @ViewBuilder private var enterKey: some View {
            if bolusInProgressForEntry {
                bolusInProgressView
            } else {
                Button {
                    let shownBolus = state.amount
                    guard state.mayUseBolus(shown: shownBolus) else { return }
                    if bolusWarning.shouldConfirm {
                        bolusToConfirm = shownBolus
                        showConfirmDialogForBolusing = true
                    } else {
                        state.invokeTreatmentsTask(shownBolus: shownBolus)
                    }
                } label: {
                    taskButtonLabel
                        .font(.headline)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(enterKeyColor, in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                }
                .buttonStyle(KeypadButtonStyle())
                .disabled(disableTaskButton)
                .glassActionSheet(
                    Text(bolusWarning.warningMessage + " Bolus \(bolusToConfirm.description) U?"),
                    isPresented: $showConfirmDialogForBolusing,
                    actions: [
                        GlassSheetAction(
                            verbatim: bolusWarning.warningMessage
                                .isEmpty ? String(localized: "Enact Bolus") :
                                String(localized: "Ignore Warning and Enact Bolus"),
                            role: bolusWarning.warningMessage.isEmpty ? nil : .destructive
                        ) {
                            state.invokeTreatmentsTask(shownBolus: bolusToConfirm)
                        }
                    ]
                )
            }
        }

        private var enterKeyColor: Color {
            if limitExceeded { return Color(.systemRed) }
            return disableTaskButton ? Color(.systemGray) : Color(.systemBlue)
        }

        /// Card-style in-progress visualizer matching Home's `bolusView` look:
        /// insulin-tinted background, cross.vial.fill icon, "Bolusing" + "X of Y U" text,
        /// xmark.app cancel, gradient progress bar overlaid at the bottom.
        @ViewBuilder private var bolusInProgressView: some View {
            let progress = state.bolusProgress ?? 0
            let bolusTotal = state.lastPumpBolus?.bolus?.amount as Decimal?
            let bolusFraction = (bolusTotal ?? 0) * progress
            let bolusString: String = {
                guard let bolusTotal = bolusTotal else { return String(localized: "Bolus In Progress...") }
                return (bolusProgressFormatter.string(from: bolusFraction as NSNumber) ?? "0")
                    + String(localized: " of ", comment: "Bolus string partial message: 'x U of y U' in home view")
                    + (Formatter.decimalFormatterWithThreeFractionDigits.string(from: bolusTotal as NSNumber) ?? "0")
                    + String(localized: " U", comment: "Insulin unit")
            }()
            let bolusLabel = state.bolusStatus == .inProgress ? String(localized: "Bolusing") : String(localized: "Initiating…")

            ZStack {
                // background card
                RoundedRectangle(cornerRadius: 15)
                    .fill(
                        colorScheme == .dark
                            ? Color(red: 0.03921568627, green: 0.133333333, blue: 0.2156862745)
                            : Color.insulin.opacity(0.2)
                    )
                    .frame(height: 56)
                    .shadow(
                        color: colorScheme == .dark
                            ? Color(red: 0.02745098039, green: 0.1098039216, blue: 0.1411764706)
                            : Color.black.opacity(0.33),
                        radius: 3
                    )

                // bolus content
                HStack {
                    Image(systemName: "cross.vial.fill")
                        .font(.system(size: 25))

                    Spacer()

                    VStack {
                        Text(bolusLabel)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(bolusString)
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 5)

                    Spacer()

                    if state.bolusStatus == .inProgress {
                        Button { state.cancelBolus() } label: {
                            Image(systemName: "xmark.app")
                                .font(.system(size: 25))
                        }.tint(Color.tabBar)
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Cancel bolus")
                    } else if state.bolusStatus == .initiating {
                        ProgressView()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.trailing, 8)
            }
            .padding(.horizontal, 10)
            .overlay(alignment: .bottom) {
                BolusProgressBar(progress: progress)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 15))
        }

        private var taskButtonLabel: some View {
            if pumpBolusLimitExceeded {
                return Text("Max Bolus of \(state.maxBolus.description) U Exceeded")
            } else if externalBolusLimitExceeded {
                return Text("Max External Bolus of \(state.maxExternal.description) U Exceeded")
            } else if carbLimitExceeded {
                return Text("Max Carbs of \(state.maxCarbs.description) g Exceeded")
            } else if fatLimitExceeded {
                return Text("Max Fat of \(state.maxFat.description) g Exceeded")
            } else if proteinLimitExceeded {
                return Text("Max Protein of \(state.maxProtein.description) g Exceeded")
            }

            if state.isWaitingForDose {
                return Text("Working out the bolus…")
            }

            let hasInsulin = state.amount > 0
            let hasCarbs = state.carbs > 0
            let hasFatOrProtein = state.fat > 0 || state.protein > 0
            let bolusString = state
                .externalInsulin ? String(localized: "External Insulin \(state.amount.formatted()) U") :
                String(localized: "Enact Bolus")

            // Note: when a pump bolus is in progress, the row is rendered by `bolusInProgressView`
            // (Home-style card), so this label's in-progress branch is intentionally absent.

            if !state.externalInsulin,
               let label = QuickMeal.screenLabel(
                   carbs: state.carbs, units: state.amount, hasFatOrProtein: hasFatOrProtein
               )
            {
                return Text(label)
            }

            switch (hasInsulin, hasCarbs, hasFatOrProtein) {
            case (true, true, true):
                return Text("Log Meal and \(bolusString)")
            case (true, true, false):
                return Text("Log Carbs and \(bolusString)")
            case (true, false, true):
                return Text("Log FPU and \(bolusString)")
            case (true, false, false):
                return Text(state.externalInsulin ? String(localized: "Log External Insulin \(state.amount.formatted()) U") : String(localized: "Enact Bolus"))
            case (false, true, true):
                return Text("Log Meal")
            case (false, true, false):
                return Text("Log Carbs")
            case (false, false, true):
                return Text("Log FPU")
            default:
                return Text("Continue Without Treatment")
            }
        }

        private var pumpBolusLimitExceeded: Bool {
            !state.externalInsulin && state.amount > state.maxBolus
        }

        private var externalBolusLimitExceeded: Bool {
            state.externalInsulin && state.amount > state.maxExternal
        }

        private var carbLimitExceeded: Bool {
            state.carbs > state.maxCarbs
        }

        private var fatLimitExceeded: Bool {
            state.fat > state.maxFat
        }

        private var proteinLimitExceeded: Bool {
            state.protein > state.maxProtein
        }

        private var limitExceeded: Bool {
            pumpBolusLimitExceeded || externalBolusLimitExceeded || carbLimitExceeded || fatLimitExceeded || proteinLimitExceeded
        }

        private var bolusInProgressForEntry: Bool {
            // .initiating covers pumps that take a few seconds before reporting progress
            (state.bolusProgress != nil || state.bolusStatus == .initiating) &&
                state.amount > 0 && !state.externalInsulin
        }

        private var disableTaskButton: Bool {
            bolusInProgressForEntry || state.isSubmitting || state.isWaitingForDose || limitExceeded
        }
    }

    private struct KeypadButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
        }
    }

    struct DividerDouble: View {
        var body: some View {
            VStack(spacing: 2) {
                Rectangle()
                    .frame(height: 1)
                    .foregroundColor(.gray.opacity(0.65))
                Rectangle()
                    .frame(height: 1)
                    .foregroundColor(.gray.opacity(0.65))
            }
            .frame(height: 4)
            .padding(.vertical)
        }
    }

    struct DividerCustom: View {
        var body: some View {
            Rectangle()
                .frame(height: 1)
                .foregroundColor(.gray.opacity(0.65))
                .padding(.vertical)
        }
    }
}
