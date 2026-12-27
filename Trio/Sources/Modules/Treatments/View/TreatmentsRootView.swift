import Charts
import CoreData
import LoopKitUI
import SwiftUI
import Swinject

extension Treatments {
    struct RootView: BaseView {
        enum FocusedField {
            case carbs
            case fat
            case protein
            case bolus
        }

        @FocusState private var focusedField: FocusedField?

        let resolver: Resolver

        @State var state = StateModel()

        @State private var showPresetSheet = false
        @State private var autofocus: Bool = true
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

        private var mealFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 3
            formatter.maximumFractionDigits = 0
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

        private var bolusFieldAmount: Binding<Decimal> {
            Binding(
                get: { state.amount },
                set: { state.bolusFieldChanged(to: $0) }
            )
        }

        @ViewBuilder private func proteinAndFat() -> some View {
            HStack {
                HStack {
                    Text("Fat")
                    TextFieldWithToolBar(
                        text: $state.fat,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .fat) },
                        nextTextField: { focusedField = nextField(from: .fat) },
                        unitsText: String(localized: "g", comment: "Units for carbs")
                    )
                    .focused($focusedField, equals: .fat)
                }

                Divider().foregroundStyle(.primary).fontWeight(.bold).frame(width: 10)

                HStack {
                    Text("Protein")
                    TextFieldWithToolBar(
                        text: $state.protein,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .protein) },
                        nextTextField: { focusedField = nextField(from: .protein) },
                        unitsText: String(localized: "g", comment: "Units for carbs")
                    )
                    .focused($focusedField, equals: .protein)
                }
            }
        }

        @ViewBuilder private func carbsTextField() -> some View {
            HStack {
                Text("Carbs")
                Spacer()
                TextFieldWithToolBar(
                    text: $state.carbs,
                    placeholder: "0",
                    keyboardType: .numberPad,
                    numberFormatter: mealFormatter,
                    showArrows: true,
                    previousTextField: { focusedField = previousField(from: .carbs) },
                    nextTextField: { focusedField = nextField(from: .carbs) },
                    unitsText: String(localized: "g", comment: "Units for carbs")
                )
                .focused($focusedField, equals: .carbs)
            }
        }

        /// Determines the next field to focus on based on the current focused field.
        ///
        /// This function handles the tab order navigation between input fields,
        /// taking into account whether fat/protein fields are visible based on user settings.
        ///
        /// - Parameter current: The currently focused field
        /// - Returns: The next field that should receive focus, or nil if there is no next field
        private func nextField(from current: FocusedField) -> FocusedField? {
            // If fat/protein fields are hidden, skip them in navigation
            let showFPU = state.useFPUconversion

            switch current {
            case .fat:
                return .protein
            case .protein:
                return .bolus
            case .carbs:
                return showFPU ? .fat : .bolus
            case .bolus:
                return .carbs
            }
        }

        /// Determines the previous field to focus on based on the current focused field.
        ///
        /// This function handles the reverse tab order navigation between input fields,
        /// taking into account whether fat/protein fields are visible based on user settings.
        ///
        /// - Parameter current: The currently focused field
        /// - Returns: The previous field that should receive focus, or nil if there is no previous field
        private func previousField(from current: FocusedField) -> FocusedField? {
            let showFPU = state.useFPUconversion

            switch current {
            case .fat:
                return .carbs
            case .protein:
                return .fat
            case .carbs:
                return .bolus
            case .bolus:
                return showFPU ? .protein : .carbs
            }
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
                    if isFresh {
                        Text(latest.directionEnum?.symbol ?? "").font(.title3.bold())
                    } else {
                        Text("\(max(0, Int(now.timeIntervalSince(date) / 60))) min ago").font(.footnote).foregroundStyle(.orange)
                    }
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("--").font(.title2.bold()).foregroundStyle(.secondary)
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
                VStack {
                    List {
                        Section {
                            statusBar
                        }
                        .listRowInsets(Config.rowInsets)
                        .listRowBackground(Color.chart)

                        Section {
                            carbsTextField()

                            if state.useFPUconversion {
                                proteinAndFat()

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

                            HStack {
                                Text("Bolus")
                                Button(action: {
                                    state.showInfo.toggle()
                                }, label: {
                                    Image(systemName: "info.circle")
                                })
                                    .foregroundStyle(.blue)
                                    .buttonStyle(PlainButtonStyle())
                                    .accessibilityLabel(Text("About the recommendation"))

                                if showsRecommendation { recommendationButton }

                                Spacer()
                                TextFieldWithToolBar(
                                    text: bolusFieldAmount,
                                    placeholder: "0",
                                    textColor: colorScheme == .dark ? .white : .blue,
                                    maxLength: 5,
                                    userWillEdit: { state.userTypedBolus() },
                                    numberFormatter: formatter,
                                    showArrows: true,
                                    previousTextField: { focusedField = previousField(from: .bolus) },
                                    nextTextField: { focusedField = nextField(from: .bolus) },
                                    unitsText: String(localized: "U", comment: "Units for bolus amount")
                                ).focused($focusedField, equals: .bolus)
                                    .onChange(of: state.amount) {
                                        // A filled-in dose comes with its own forecast.
                                        guard !state.isFollowingBolus else { return }
                                        Task {
                                            await state.updateForecasts()
                                        }
                                    }
                            }

                            if let notice = state.notice {
                                Text(notice.text)
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                            }

                            HStack {
                                Text("External Insulin")
                                Spacer()
                                Toggle("", isOn: $state.externalInsulin).toggleStyle(CheckboxToggleStyle())
                            }

                            if !bolusWarning.warningMessage.isEmpty {
                                Text(bolusWarning.warningMessage)
                                    .font(.subheadline)
                                    .foregroundStyle(bolusWarning.color)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }
                        }
                        .listRowInsets(Config.rowInsets)
                        .listRowBackground(Color.chart)
                        .disabled(state.isSubmitting)

                        treatmentButton
                    }
                    .listSectionSpacing(Config.sectionGap)
                    .contentMargins(.vertical, Config.sectionGap, for: .scrollContent)
                    .environment(\.defaultMinListRowHeight, Config.rowHeight)
                }
                .blur(radius: state.isAwaitingDeterminationResult ? 5 : 0)

                if state.isAwaitingDeterminationResult {
                    CustomProgressView(text: progressText.displayName)
                }
            }
            .padding(.top)
            .ignoresSafeArea(edges: .top)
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

                    // The screen has to finish opening before a field can take the focus.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        if focusedField == nil { focusedField = .carbs }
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

        var treatmentButton: some View {
            let shouldDisplayBolusProgress = bolusInProgressForEntry

            var treatmentButtonBackground = Color(.systemBlue)
            if limitExceeded {
                treatmentButtonBackground = Color(.systemRed)
            } else if disableTaskButton {
                treatmentButtonBackground = Color(.systemGray)
            }

            return Section {
                if shouldDisplayBolusProgress {
                    bolusInProgressView
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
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
                        HStack {
                            taskButtonLabel
                        }
                        .font(.headline)
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .frame(height: 35)
                    }
                    .disabled(disableTaskButton)
                    .listRowInsets(Config.rowInsets)
                    .listRowBackground(treatmentButtonBackground)
                    .shadow(radius: 3)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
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
            let bolusString = state.externalInsulin ? String(localized: "External Insulin") : String(localized: "Enact Bolus")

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
                return Text(state.externalInsulin ? String(localized: "Log External Insulin") : String(localized: "Enact Bolus"))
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
