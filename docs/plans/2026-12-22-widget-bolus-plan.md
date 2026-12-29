# Widget Bolus Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Confirming carbs on the medium widget also gives Beta's recommended bolus, unless "Carbs only" is tapped.

**Architecture:** The app works out a dose for each preset whenever its inputs change and puts them in the widget's snapshot, so the extension can show a dose without waking the app. "Log" runs in the app: it claims the choice, works the dose out again, runs every check, saves carbs, then boluses. The rules are pure Swift with injected closures, tested on Linux; one thin file wires them to the pump and storage, and is written so the Garmin app can use it too.

**Tech Stack:** Swift, App Intents, WidgetKit, Swift Testing, Xcode project edited by hand.

**Spec:** `docs/plans/2026-12-22-widget-bolus-design.md`. Existing widget: `docs/plans/2026-12-22-carb-widget-design.md`.

## Global Constraints

- Work only in `/home/benwi/dev/beta/.worktrees/widget-bolus`, branch `widget-bolus`. Never stash.
- A choice lives 30 s (`selectionLifetime = 30`, was 10). Glucose over 10 min old, or over 60 s in the future, means no bolus. Last loop over 15 min old means no bolus.
- `bolusShortcut == .limitWithSafetyChecks`, max carbs, max bolus, max IOB and the recent-bolus check all pass before anything is saved.
- Pass `minPredBG: nil` to the calculator, never 54. No change to the algorithm, the calculator or `BolusSafetyValidator`.
- A dose is given only if the fresh dose equals the one on the button. Never rounded or trimmed to fit.
- "NOT given" only when certain. A bolus is never sent twice, retried, or sent more than 25 s after the tap.
- One writer per stored value: the extension writes `carbWidget.selection`; the app writes everything else.
- User-facing text uses `String(localized:)`. The fork is public: no names, health data or keys in code or commits.
- The box has no Xcode. Local check: `LinuxTests/run.sh`. New Swift files need `project.pbxproj` entries; copy how `CarbWidgetLogger.swift` (app) and `CarbWidget.swift` (app and extension) are listed. Files in `LiveActivity/Views/` join by themselves.
- Never `--no-verify`. Never loosen a test to pass. End commits with this session's two attribution lines, as in `git log -1`.

## Review Focus

- iOS suspends Beta after the carbs save and resumes it minutes later: no late bolus, and the widget says it was not given (Task 1).
- Beta is killed after the bolus command: the widget says check Beta, and offers no bolus until Beta is opened (Task 1).
- A loop delivers a small bolus between the check and ours: carbs are saved, "Bolus NOT given" (Task 1).
- A bolus was given after the last loop, so the calculator's insulin on board is out of date: no offer (Task 2).
- The pump accepts, then the loop run that follows is slow: the widget still reports success at once (Tasks 1 and 2).

---

### Task 1: The rules

**Files:** Create `Trio/Sources/Services/BolusSafety/BolusOffer.swift` (pure Foundation, app and extension). Modify `Trio/Sources/Models/CarbWidget.swift`, `Trio/Sources/Shortcuts/CarbWidget/CarbWidgetLogger.swift`, `LinuxTests/run.sh`, `project.pbxproj`. Test `TrioTests/BolusOfferTests.swift` (new, Linux too) and `TrioTests/CarbWidgetTests.swift`.

**Interfaces, produces:**

```swift
enum BolusOffer: Codable, Equatable {
    case dose(Decimal)
    case none(Reason)

    enum Reason: String, Codable, Error {
        case off, oldGlucose, noLoop, noData, pumpBusy, recentBolus, maxIOB, maxBolus, notNeeded
        var text: String        // short and plain, e.g. "recent bolus", "glucose is old", "bolusing is off in settings"
    }
    struct Inputs {
        var allowed: Bool; var glucoseDate: Date?; var loopDate: Date; var iobKnown: Bool
        var pumpReady: Bool; var bolusSinceLoop: Bool; var recommended: Decimal
    }
    /// The first failing check wins, in the order off, oldGlucose, noLoop, noData, pumpBusy, recentBolus (bolusSinceLoop), notNeeded.
    static func decide(_ inputs: Inputs, now: Date) -> BolusOffer
}
enum BolusResult: Equatable { case started, notGiven(reason: String), unknown }

// CarbWidget
Snapshot.doses: [Int: BolusOffer]?          // optional, so a snapshot from an older build still decodes
Selection.offer: BolusOffer?                // fixed when chosen
Selection.doseChanged: Bool?                // true on an offer the app made because the dose moved
Saving.units: Decimal?
Outcome: add .bolused(grams: Int, units: Decimal, at: Date), .bolusNotGiven(grams: Int, reason: String, at: Date), .bolusUnknown(grams: Int, units: Decimal, at: Date)
State.unsettledBolus: Bool                  // decode missing as false
State.reoffer: Selection?                   // written by the app
State.select(_ grams: Int, offer: BolusOffer?, maxCarbs: Decimal?, now: Date)
State.claim(id: String, withBolus: Bool, now: Date) -> Claim
State.offerAgain(_ selection: Selection, offer: BolusOffer, now: Date)
State.appOpened(now: Date)

// CarbWidgetLogger
let dose: (_ grams: Int) async -> BolusOffer
let bolus: (_ units: Decimal, _ report: @escaping (BolusResult) -> Void) async -> Void
func log(selectionID: String, withBolus: Bool, tappedAt: Date) async
```

- [ ] **Step 1: Write failing tests.** `decide`: each reason, in order; 600 s old allowed, 601 s not; 61 s in the future not; loop 900 s old allowed, 901 s not; recommended 0 or below is `.none(.notNeeded)`; otherwise `.dose(recommended)`.
  State:
  - `offerLastsThirtySeconds`: 29.9 s claims, 30 s is `.expired`.
  - `bolusNeedsADose`: `claim(withBolus: true)` on a selection without `.dose` is `.superseded` and starts no save.
  - `claimWithBolusIsUnsettled`: sets `saving.units` and `unsettledBolus`. Carbs only sets neither.
  - `unsettledBlocksOffers`: while `unsettledBolus` is true, `select` stores `.none(.noData)` in place of any dose. Carbs can still be chosen.
  - `openingBetaSettles`: `appOpened` clears `unsettledBolus` and an overdue `saving`, but touches neither while a save is running.
  - `reofferIsReadBack`: after `offerAgain`, `Store.state.selection` is the new choice with a new id and `doseChanged == true`; a newer choice from the extension wins; the claimed one cannot come back.
  - `oldStoredValuesDecode`: JSON of `State` and `Snapshot` without the new keys decodes.
  Logger, with fakes that record calls in order:
  - `runsInOrder`: 30 g, 3.1 U → `["dose", "saveCarbs", "bolus"]`, outcome `.bolused`.
  - `carbsOnlyNeverBoluses`: `withBolus: false` → `["saveCarbs"]`, outcome `.logged`.
  - `refusalTouchesNothing`: for every `Reason`, no save, no bolus, `.failed` naming the reason.
  - `changedDoseAsksAgain`: shown 3.1, fresh 2.9 → no calls after `dose`; `state.selection` offers 2.9 with a new id; the old id cannot log.
  - `doubleTapGivesOnce`: 20 at once, plus a late repeat, plus "Carbs only" on the same choice → one save, one bolus.
  - `carbsFailStopsBolus`: `.failed`, no bolus, `unsettledBolus` false.
  - `lateAfterSave`: clock passes 25 s during the save → no bolus, `.bolusNotGiven`.
  - `notGivenAndUnknown`: `.notGiven` → `.bolusNotGiven`, settled. `.unknown`, or `bolus` returning without a report → `.bolusUnknown`, still unsettled.
  - `reportsBeforeBolusReturns`: the outcome is stored when `report` is called, not when `bolus` returns. A second report changes nothing.
  - `failedStartIsCertain`: not ready → `.failed`, settled, no bolus.
- [ ] **Step 2:** Add the new files to `LinuxTests/run.sh`; run it. Expected: does not compile.
- [ ] **Step 3: Implement.** Order in `log`: claim; wait until ready; max carbs; `dose` (bolus only); compare with the choice; `maySave`; save; `maySave` again; `bolus`. Keep the live wiring in the existing `extension CarbWidgetLogger`, which the Linux script removes; until Task 2 it passes `.none(.off)` and a `bolus` that reports `.notGiven`. `LogWidgetCarbsIntent` passes `withBolus: false` for now.
- [ ] **Step 4:** Run all of `LinuxTests/run.sh`. Expected: pass. Commit.

### Task 2: Wire it to Beta and draw it

**Files:** Create `Trio/Sources/Services/BolusSafety/BolusOfferLive.swift` (app only). Modify `CarbWidgetLogger.swift` (live), `CarbWidgetIntents.swift`, `CarbWidgetSnapshotWriter.swift`, `TrioApp.swift`, `LiveActivity/Views/CarbWidgetView.swift`, `project.pbxproj`. Test: `BolusOfferTests.swift`, Mac-only part inside `#if canImport(CoreData)`.

**Interfaces, consumes** Task 1. **Produces** (for the Garmin app too):

```swift
final class BolusOfferService: Injectable {
    init(resolver: Resolver)
    func offer(grams: Int) async -> BolusOffer
    func bolus(_ units: Decimal, report: @escaping (BolusResult) -> Void) async
    static func result(success: Bool, message: String) -> BolusResult
}
```

- [ ] **Step 1: Failing test** `enactResults`: `true` → `.started`; `false` with APSManager's exact pre-pump text (`String(localized: "Error! Failed to enact bolus.", comment: "Error message for enacting a bolus")`) → `.notGiven`; `false` with any other text → `.unknown`.
- [ ] **Step 2: Implement `BolusOfferService`.** `offer` follows `recommendation` in `git show quick-meal:Trio/Sources/Shortcuts/Meal/MealIntentRequest.swift`. `bolusSinceLoop` is `fetchTotalRecentBolusAmount(since: apsManager.lastLoopDate) > 0`; `iobKnown` is `iobService.currentIOB != nil`; `pumpReady` is false with no pump, suspended or bolusing. A `.dose` must then pass `bolusSafetyValidator.validate`; map each rejection to its reason, and any thrown error to `.noData`. `bolus` checks the setting again, then calls `apsManager.enactBolus(amount:isSMB: false)` and reports from its callback.
- [ ] **Step 3: Snapshot.** The writer also refreshes on changes to `OrefDetermination`, `PumpEventStored`, `BolusStored` and `CarbEntryStored`, waits 1 s to gather bursts, and fills `doses` for every preset. Glucose must never wait on doses, and a failure in them leaves `doses` nil.
- [ ] **Step 4: Intents and app.** `SelectWidgetCarbsIntent` passes `store.snapshot?.doses?[grams]`. `LogWidgetCarbsIntent` gains `@Parameter var withBolus: Bool`. `TrioApp` calls `appOpened` when the scene becomes active, then reloads the widget.
- [ ] **Step 5: View.** With a live `.dose` and glucose that isn't stale: `Log 30 g + bolus 3.1 U` (prominent, green, up to 2 lines) and `Carbs only` (bordered) beside it, about 2:1. With `doseChanged`, a small line above: `Dose changed`. Without a dose: `Log 30 g`, with `No bolus: <reason>` in small text below. Results: `Logged 30 g at 14:05. Bolus 3.1 U started.` (green); `Logged 30 g. Bolus NOT given: <reason>` and `Logged 30 g. Bolus not confirmed. Check Beta.` (red). Overdue save with units: `30 g and 3.1 U may have gone through. Check Beta.` (red). Units are formatted for the user's locale without losing decimals.
- [ ] **Step 6:** Run `LinuxTests/run.sh`, commit, push. The controller runs the GitHub Mac tests: `gh workflow run unit_tests.yml -R wingrover/beta --ref widget-bolus -f runner=macos-26-intel`. Expected: green.

### Task 3: Whole-branch review and hand over

- [ ] Fresh reviewer against the spec, Global Constraints and Review Focus. Fix findings, rerun both test sets.
- [ ] Open the PR (`-R wingrover/beta`, base `beta`), stating that no insulin has been given with it. No TestFlight build until the carb widget passes its phone checks.
