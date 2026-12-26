# Review: Beta fills in the bolus on the meal screen

**Preview:** needs a TestFlight build; not in build 62.
**Spec:** `docs/plans/2026-10-06-quick-meal-design.md`, narrowed to the meal screen.

**No insulin has been given with this code, and it has not run on a phone.** It is built on the Garmin branch (#3), so it merges after #1, #2 and #3.

## What changed
- Type the carbs and the bolus fills in. One button says what it will do: "Log 40 g + bolus 4.2 U".
- Type your own bolus and it stops following. The Recommendation button starts it following again.
- Face ID comes before anything is saved. If it's cancelled, your entry stays on screen.
- A dose Beta filled in is checked again after Face ID: glucose and loop under 15 minutes old, the dose unchanged, the pump ready, and no recent bolus missing from Beta's figures. If any check fails, nothing is saved and a line says why.
- If the pump fails after the carbs are saved, the message says the carbs were saved.

## Checklist: no insulin
- [ ] The screen opens on the carbs field, and the bolus follows as you type carbs.
- [ ] Tap into the bolus field without typing, then change the carbs: it still follows. Do the same after typing a second decimal point.
- [ ] Type your own bolus, then change the carbs: yours stays.
- [ ] Cancel Face ID: nothing is saved and your entry is still there.
- [ ] Tick External Insulin: the filled-in dose clears.
- [ ] Typing still works on another screen, such as adding a glucose reading.

## Checklist: with a dose you'd be taking anyway
- [ ] Carbs appear once and the dose on the button once in Beta's history.
- [ ] Open the screen again a few minutes later: it doesn't give the same dose twice.
- [ ] If the low-glucose warning appears, confirming it still gives the dose.

## Decisions made while building
1. A filled-in dose is refused when a recent bolus may be missing from Beta's figures. You can still type a dose. (Cost if wrong: typing it by hand for a few minutes after a bolus.)
2. A typed dose keeps Beta's older, lighter checks. (An out-of-date dose you type yourself isn't caught.)
3. External insulin now asks for Face ID before its carbs are saved. (None expected.)

## What the agent verified
- Mac tests on `b427c936f`: 1020 app and 226 algorithm tests pass ([run](https://github.com/wingrover/beta/actions/runs/51893381639)). Linux tests: 451 pass.
- Two independent reviews. The first found that a filled-in dose could be out of date or miss a recent bolus; fixed. The second found one way round those checks, through External Insulin; fixed. I read that last fix myself; it had no separate review.
- The code that reads recent boluses and the pump for the last check has no direct test. The rules it uses do.

## Noticed, not filed
- While a pump bolus is running, its progress card replaces the button, so carbs can't be logged alone unless you clear the bolus.
- "Glucose data is stale" can appear after a dose was given. It did before this change too.

## Migrations
None.
