# Garmin Bolus App Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Forerunner 955 app that takes carbs, shows Beta's suggested dose and gives the bolus through Beta, with no way to dose twice.

**Architecture:** The watch app sends small dictionaries over the Garmin link `BaseGarminManager` already owns. Beta's side is three pure Swift files (messages, ledger, service with injected closures), testable on Linux, plus one thin file wiring them to the pump and storage. The watch displays and asks; it computes no dose.

**Tech Stack:** Swift (Swift Testing), ConnectIQ iOS SDK 1.8+, Monkey C for `fr955`.

**Spec:** `docs/plans/2026-12-22-garmin-bolus-design.md`. **Screens:** https://specs.homecourt.au/beta/garmin-bolus-screens (source `~/dev/specs/beta/garmin-bolus-screens.html`).

## Global Constraints

- An offer lives 60 s by Beta's clock and is used once. Its use is written to disk before anything else happens.
- Glucose more than 10 minutes old, or dated over 60 s in the future: no offer, no dose.
- Max bolus, max IOB, max carbs, recent-bolus check and `bolusShortcut == .limitWithSafetyChecks` are all checked before carbs are saved.
- "Not given" only when certain. A pump error after the command was sent is `unknown`.
- No code path sends a dose without a fresh UP then START, within 10 s.
- Pass `minPredBG: nil` to the calculator, never 54.
- Keep edits to upstream files small. Don't touch the Apple Watch code.
- The fork is public: no names, health data, keys or logins in commits. The Garmin developer key stays at `~/.config/connectiq/developer_key.der`, mode 600.
- No task gives insulin. Only the owner does, in Task 6.
- New Swift files go into the Xcode project by the recipe in `~/dev/beta/.superpowers/sdd/2026-10-06-quick-meal-plan/pbxproj-recipe.md`.
- User-facing Swift text uses `String(localized:)`. Commits carry the session's attribution lines.

## Messages (shared by both sides)

Whole numbers only: `cu` is hundredths of a unit (4.2 U = 420), `g` grams, `bg` mg/dL, times are seconds.

| From | Message |
|---|---|
| Watch | `{t:"status", n}` · `{t:"offer", g}` · `{t:"give", id, g, cu, w}` · `{t:"outcome", id}` · `{t:"stop", id}` |
| Beta | `{t:"status", n, bg, trend, age, mmol, iob, step, maxcu, maxg, ok, why}` (`iob`, `step`, `maxcu` in hundredths; `mmol`, `ok` are 0/1) |
| Beta | `{t:"offer", id, g, cu, ttl}`, or `{t:"no", why}` |
| Beta | `{t:"result", id, s, g, cu, done, why}` (`done` = hundredths given so far) |

`w` is the whole seconds from when the offer reached the watch to when `give` was sent. Beta takes it from the offer's age to see how long the message was held up. Over 10 s, or a `w` that is missing, negative or over 2 s more than the offer's age: the offer is closed as `refused`/`expired` and nothing is given. A repeated `give` for a used offer reports that offer's state, whatever its `w`.

`n` numbers a status ask and Beta echoes it, so a queued old reply is never shown as current.

`s`: `working`, `delivering`, `delivered`, `stopped`, `endedEarly`, `carbsOnly`, `refused`, `carbsNotBolus`, `unknown`, `notFound`.
`why`: `off`, `oldGlucose`, `noLoop`, `noData`, `maxCarbs`, `maxBolus`, `maxIOB`, `recentBolus`, `pumpBusy`, `unconfirmed`, `expired`, `used`, `saveFailed`, `badRequest`.

## Files

| File | Job |
|---|---|
| `Trio/Sources/Services/WatchBolus/WatchBolusMessage.swift` | parse and build messages |
| `Trio/Sources/Services/WatchBolus/WatchBolusLedger.swift` | offers and outcomes on disk |
| `Trio/Sources/Services/WatchBolus/WatchBolusService.swift` | the rules and their order |
| `Trio/Sources/Services/WatchBolus/WatchBolusLive.swift` | wiring to pump, storage, settings |
| `Trio/Sources/Services/WatchManager/GarminManager.swift` | register the app, route its messages |
| `TrioTests/WatchBolusTests.swift` | tests, also run by `LinuxTests/run.sh` |
| `Garmin/BolusApp/` | watch app; `Garmin/build.sh` builds and tests it |

## Review Focus

- The phone delivers a `give` minutes late, after waking: nothing happens, reply `expired` (Task 3).
- Beta is killed after saving carbs, before the pump answers: on restart that offer reads `unknown` (Task 2).
- The loop starts its own bolus between the check and ours: carbs are saved, reply `carbsNotBolus` (Task 3).
- The watch app is closed mid-dose and reopened: it asks for that offer's outcome before allowing a new one (Task 5).
- The phone is locked when the ledger is written: the write works, or the dose is refused (Task 2).

---

### Task 1: Link test, no insulin (go/no-go)

**Files:** Create `Garmin/BolusApp/{manifest.xml,monkey.jungle,source/BolusApp.mc,source/Link.mc,resources/}`, `Garmin/build.sh`, `Garmin/README.md`. Modify `GarminManager.swift`.

**Interfaces:** Produces `static let bolusAppUUID: UUID` in `BaseGarminManager`; `Link.send(msg as Dictionary, onFail as Method) as Void` and `Link.onReply as Method(msg as Dictionary) as Void` in Monkey C.

- [ ] **Step 1:** Install Java and the Connect IQ SDK under `~/.local/share/connectiq` on the box, after checking the current method in Garmin's docs. Device files need the owner's Garmin login: stop and give him one script or one step for that. Generate the developer key at the path above.
- [ ] **Step 2:** Create a `watch-app` for `fr955` named "Beta Bolus" with a new UUID. `Garmin/build.sh` builds `Garmin/BolusApp/bin/BolusApp.prg` and exits non-zero on any compiler error.
- [ ] **Step 3:** The app sends `{t:"status"}` on open and on START. It shows the glucose, its age, the seconds the reply took, and a running count of asked and answered. No answer in 10 s counts as a miss.
- [ ] **Step 4:** In `registerDevices`, always register `bolusAppUUID` for messages. Keep it in its own `bolusApps` array, **not** `watchApps`, so watch face broadcasts never reach it. In `receivedMessage`, route on its UUID before the existing string check; answer `status` with `bg`, `trend`, `age`, `iob` and `mmol`. Every other `t` is logged and ignored.
- [ ] **Step 5:** Run `Garmin/build.sh` (exit 0), then the GitHub Mac tests on this branch (`gh workflow run unit_tests.yml -R wingrover/beta --ref garmin-bolus`, green). Commit.
- [ ] **Step 6: STOP for the owner.** He installs the TestFlight build and the watch app, locks the phone in a pocket for 2 hours, then presses START 10 times with a few minutes between. **Pass: 10 of 10 answered within 10 s, with current glucose.** Anything less: stop, report the numbers, and bring him the server fallback. Task 2 may be built while waiting; Tasks 3 to 6 may not.

### Task 2: Messages and ledger

**Files:** Create `WatchBolusMessage.swift`, `WatchBolusLedger.swift`, `TrioTests/WatchBolusTests.swift`. Modify `LinuxTests/run.sh` to include the pure WatchBolus files and tests.

**Interfaces:** Produces:

```swift
enum WatchBolus {
    enum Request: Equatable { case status, offer(grams: Int), give(id: String, grams: Int, centiunits: Int), outcome(id: String), stop(id: String)
        init?(_ message: Any) }
    enum Reason: String, Codable { /* the `why` values */ }
    enum Phase: String, Codable { case offered /* plus the `s` values except notFound */ }
    struct Entry: Codable, Equatable { let id: String; let grams: Int; let offeredAt: Date; var centiunits: Int; var doneCentiunits: Int; var phase: Phase; var reason: Reason? }
    enum Claim: Equatable { case claimed(Entry), expired, used, notFound, notSaved }
}
final class WatchBolusLedger {
    init(file: URL, now: @escaping () -> Date)
    func offer(grams: Int, centiunits: Int) -> WatchBolus.Entry?          // nil if it could not be written
    func claim(id: String, grams: Int, centiunits: Int) -> WatchBolus.Claim
    func finish(id: String, phase: WatchBolus.Phase, done: Int, reason: WatchBolus.Reason?)
    func entry(_ id: String) -> WatchBolus.Entry?
}
```

- [ ] **Step 1:** Write failing tests:
  - `parsesNumbersFromTheWatch`: `g` and `cu` arrive as `NSNumber`; missing, negative, fractional or string values give `nil`.
  - `claimWorksOnce`: first `.claimed`, second `.used`.
  - `claimExpires`: at 59 s `.claimed`; at 60 s `.expired`; with the clock set back, `.expired`.
  - `gramsMustMatchTheOffer`: an offer for 45 g claimed with 60 g returns `.notFound` and leaves the offer unused.
  - `twentyClaimsAtOnce`: 20 concurrent claims give exactly one `.claimed`.
  - `restartMakesWorkUnknown`: an entry in `working` or `delivering` reads `unknown` from a new ledger on the same file.
  - `unwritableFileRefuses`: `offer` returns `nil`, and `claim` returns `.notSaved`.
  - `corruptFileStartsEmpty`: every old id returns `.notFound`.
- [ ] **Step 2:** Run `LinuxTests/run.sh --filter WatchBolus`. Expected: fails to compile.
- [ ] **Step 3:** Implement with one lock around each read-change-write, an atomic file write, and `.completeUntilFirstUserAuthentication` protection on iOS so it works while locked. Keep entries for 24 hours. `claim` sets `working` on disk before returning.
- [ ] **Step 4:** Run the filter again, then all of `LinuxTests/run.sh`. Expected: pass. Commit.

### Task 3: The rules and their order

**Files:** Create `WatchBolusService.swift`. Extend `WatchBolusTests.swift` and `LinuxTests/run.sh`.

**Interfaces:** Consumes Task 2. Produces:

```swift
struct WatchBolusStatus { var glucose: Int?; var glucoseDate: Date?; var trend: String; var mmol: Bool; var iob: Decimal?; var step: Decimal; var maxBolus: Decimal; var maxCarbs: Decimal; var allowed: Bool; var pumpBusy: Bool }
enum WatchBolusEnact { case accepted, refused, unknown }
struct WatchBolusActions {
    var status: () async -> WatchBolusStatus
    var suggest: (_ grams: Int) async -> Decimal
    var check: (_ units: Decimal) async -> WatchBolus.Reason?   // BolusSafetyValidator; a thrown error is .noData
    var saveCarbs: (_ grams: Int) async throws -> Void
    var enact: (_ units: Decimal) async -> WatchBolusEnact
    var cancel: () async -> Bool
}
actor WatchBolusService {
    init(ledger: WatchBolusLedger, actions: WatchBolusActions, now: @escaping () -> Date)
    func handle(_ request: WatchBolus.Request, reply: @escaping ([String: Any]) -> Void) async
    func progress(_ fraction: Decimal?, reply: @escaping ([String: Any]) -> Void) async
}
```

- [ ] **Step 1:** Write failing tests, using fakes that record calls in order:
  - `giveRunsInOrder`: 45 g and 420 → `["check", "saveCarbs", "enact"]`, reply `delivering`.
  - `failedChecksTouchNothing`: for each of `off`, `oldGlucose`, `noData`, `maxCarbs`, `maxBolus`, `maxIOB`, `recentBolus` and `pumpBusy`, reply `refused` with that `why`; `saveCarbs` and `enact` never called.
  - `glucoseAgeLimit`: 600 s old is allowed, 601 s is not, 61 s in the future is not.
  - `lateGiveDoesNothing`: at 60 s, reply `refused`/`expired`, no calls.
  - `repeatedGiveDosesOnce`: the same `give` twice, also concurrently → one `enact`; the second reply reports the first one's state.
  - `carbsFailStopsBolus`: `saveCarbs` throws → `refused`/`saveFailed`, no `enact`.
  - `pumpRefusesAfterCarbs`: `.refused` → `carbsNotBolus`; with 0 g → `refused`/`pumpBusy`.
  - `pumpErrorIsUnknown`: `.unknown` → `unknown`, never `refused`.
  - `zeroUnitsLogsCarbsOnly`: 45 g, 0 → `carbsOnly`, no `enact`. 0 g with 0 → `refused`/`badRequest`.
  - `doseMustFitTheStep`: step 0.05, `cu` 423 → `refused`/`badRequest`; never rounded.
  - `progressEnds`: 0.43 then 1 then nil → `delivered`; 0.43 then nil → `endedEarly`, `done` 180 for 420 (floor to the step).
  - `stopOnlyStopsItsOwnDose`: `stop` with another id never calls `cancel`; success → `stopped`; failure → stays `delivering`.
  - `noOfferWhileBusy`: an offer while a dose is `working` or `delivering` → `no`/`pumpBusy`.
  - `noOfferWithoutData`: old glucose or missing IOB → `no` with the reason, and `suggest` not called.
- [ ] **Step 2:** Run the filter. Expected: fails to compile.
- [ ] **Step 3:** Implement. `give` claims first, then runs status checks, `check`, `saveCarbs`, `enact`. The actor is re-entrant across `await`, so safety rests on the ledger's claim, not on the actor. `progress` only affects the entry this service started.
- [ ] **Step 4:** Run all of `LinuxTests/run.sh`. Expected: pass. Commit.

### Task 4: Wire it to Beta

**Files:** Create `WatchBolusLive.swift`. Modify `GarminManager.swift`. Extend `WatchBolusTests.swift` (Mac-only part inside `#if canImport(CoreData)`).

**Interfaces:** Consumes `WatchBolusService`. Produces `WatchBolusActions.live(resolver: Resolver)` and `static func enactOutcome(success: Bool?, message: String) -> WatchBolusEnact`.

- [ ] **Step 1:** Write failing test `enactOutcomes`: `success: nil` → `.unknown`; `true` → `.accepted`; `false` with APSManager's exact pre-pump text (`String(localized: "Error! Failed to enact bolus.", comment: "Error message for enacting a bolus")`) → `.refused`; `false` with any other text → `.unknown`.
- [ ] **Step 2:** Implement the live actions. `suggest`, `saveCarbs` and `enact` follow `git show quick-meal:Trio/Sources/Shortcuts/Meal/MealIntentRequest.swift`, with the carb note "Via Garmin". `enact` returns when the pump accepts or fails, without waiting for the loop run that follows. `cancel` returns `false` if no callback comes. `pumpBusy` covers no pump, suspended, or already bolusing.
- [ ] **Step 3:** In `GarminManager`, wait on `AppReadiness.waitUntilReady()` before handling any request, send all messages from `bolusAppUUID` to the service, and forward `apsManager.bolusProgress` to it. Limit `delivering` replies to one every 2 s; always send final states. Replace Task 1's status reply with the service's.
- [ ] **Step 4:** Run `LinuxTests/run.sh`, then the GitHub Mac tests. Expected: both green. Commit.

### Task 5: Watch screens

**Files:** Create `Garmin/BolusApp/source/{Model,Screens,Input,FakeBeta,Tests}.mc`. Modify `BolusApp.mc`, `Link.mc`, `build.sh`.

**Interfaces:** Consumes the message table and `Link`. Produces `Model` with `state`, `grams`, `centiunits`, `onButton(key as Symbol)`, `onReply(msg as Dictionary)`, `onTick(nowMs as Number)`.

- [ ] **Step 1:** Write failing `(:test)` functions on `Model`:
  - `confirmNeedsUpThenStart`: START alone, UP twice, or START then UP sends nothing.
  - `confirmTimesOut`: at 10 000 ms it returns to the dose screen, and UP must be pressed again.
  - `giveIsSentOnce`: START pressed five times sends one `give`.
  - `gramsStayInRange`: steps of 5, from 0 to `maxg`. `unitsUseTheStep`: steps of `step`, from 0 to `maxcu`.
  - `changingGramsDropsTheOffer`: going back and changing grams asks for a new offer.
  - `offerRunsOut`: after `ttl` the watch asks again and shows the new dose before allowing confirm.
  - `silenceIsNotSure`: no reply 10 s after `give` → Not sure, and new offers stay locked.
  - `reopenAsksFirst`: with a saved unfinished id, opening sends `outcome` before anything else. `notFound` or `unknown` shows "Not sure. Check your phone." and unlocks only after START.
  - `backAsksBeforeStopping`: BACK while delivering shows "Stop it?"; START sends `stop`; BACK leaves the dose running.
- [ ] **Step 2:** Implement `Model`, saving the offer id to `Application.Storage` before sending `give`. The app never uses `Link`'s failure callback to send again.
- [ ] **Step 3:** Draw every screen on the screens page with its exact wording, sizes to suit the 260 × 260 display and only the 64 display colours. Every `why` has its own line of plain text. Vibrate on delivered, and differently on any warning.
- [ ] **Step 4:** `FakeBeta` answers in place of `Link` in the simulator build only, one scenario per screen. The release build must not contain it: `build.sh` checks this through the jungle's excluded annotation.
- [ ] **Step 5:** Run `Garmin/build.sh test` in the simulator (under `xvfb`). Expected: all pass. Capture each screen, compare it with the target, and publish the captures with `devdoc`, labelled as simulator pictures. Commit.

### Task 6: Joined up

- [ ] **Step 1:** Run every test again: `LinuxTests/run.sh`, `Garmin/build.sh test`, and the GitHub Mac tests. All green.
- [ ] **Step 2:** Whole-branch review by a fresh reviewer, against the safety rules and Review Focus. Fix what it finds.
- [ ] **Step 3:** `/pr`. The review note opens with the install steps and the spec's four acceptance checks. Say plainly that nothing has been tested with insulin.
- [ ] **Step 4: STOP for the owner.** He runs the four checks, using a small dose he would be taking anyway.
