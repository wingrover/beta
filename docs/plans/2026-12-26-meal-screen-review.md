# Review: Beta fills in the bolus on the meal screen

**Preview:** the TestFlight build after 62. Pictures of the real screen from the Mac tests: https://specs.homecourt.au/beta/meal-screen-pictures
**Spec:** `docs/plans/2026-10-06-quick-meal-design.md`, narrowed to the meal screen.

**No insulin has been given with this code, and it has not run on a phone.** It is built on the Garmin branch (#3), so it merges after #1, #2 and #3.

## What changed
- **New layout (2026-12-27).** One bar with glucose, trend, IOB and COB replaces the graph. The screen has its own number keypad, always showing and starting on Carbs. Its Enter key replaces the button.
- Old glucose turns grey and shows its age. IOB and COB show "--" when the last loop is over 15 minutes old.
- The low-glucose warning and other messages sit just above the keypad, so they can't scroll away from Enter.
- The first key you press on a bolus Beta filled in replaces it.
- Type the carbs and the bolus fills in. The Enter key says what it will do: "Log 40 g + bolus 4.2 U".
- Type your own bolus and it stops following. The Recommendation button starts it following again.
- Face ID comes before anything is saved. If it's cancelled, your entry stays on screen.
- A dose Beta filled in is checked again after Face ID: glucose and loop under 15 minutes old, the dose unchanged, the pump ready, and no recent bolus missing from Beta's figures. If any check fails, nothing is saved and a line says why.
- If the pump fails after the carbs are saved, the message says the carbs were saved.

## Checklist: no insulin
- [ ] The screen opens on the carbs field, and the bolus follows as you type carbs.
- [ ] Nothing needs scrolling, and no row is hidden.
- [ ] Tap Bolus without typing, then change the carbs: it still follows.
- [ ] With a bolus filled in, tap Bolus and press 4: it reads 4, not the old number with a 4 added.
- [ ] Tap Note: the keyboard covers the keypad. Close it: the keypad is back and works.
- [ ] Add a preset: the carbs go up, and the next key adds to the new number.
- [ ] Type your own bolus, then change the carbs: yours stays.
- [ ] Cancel Face ID: nothing is saved and your entry is still there.
- [ ] Tick External Insulin: the filled-in dose clears.

## Checklist: with a dose you'd be taking anyway
- [ ] Carbs appear once and the dose on the button once in Beta's history.
- [ ] Open the screen again a few minutes later: it doesn't give the same dose twice.
- [ ] If the low-glucose warning appears, confirming it still gives the dose.

## Decisions made while building
1. A filled-in dose is refused when a recent bolus may be missing from Beta's figures. You can still type a dose. (Cost if wrong: typing it by hand for a few minutes after a bolus.)
2. A typed dose keeps Beta's older, lighter checks. (An out-of-date dose you type yourself isn't caught.)
3. External insulin now asks for Face ID before its carbs are saved. (None expected.)

4. The fat and protein row still needs "Enable Fat and Protein Entries" in Meal Settings. (Cost if wrong: turning the setting on.)

## What the agent verified
- New layout: 1025 app and 226 algorithm tests pass on the Mac ([run](https://github.com/wingrover/beta/actions/runs/52041175711)). Linux tests: 455 pass. One test draws the screen at about iPhone 14 size and checks that every row is visible; I looked at the pictures. The first try hid the top rows under the title, which is now fixed and tested.
- An independent review of the new layout found the low-glucose warning could scroll away from Enter. Fixed; I read that fix myself, it had no second review.
- Before the new layout:
- Mac tests on `b427c936f`: 1020 app and 226 algorithm tests pass ([run](https://github.com/wingrover/beta/actions/runs/51893381639)). Linux tests: 451 pass.
- Two independent reviews. The first found that a filled-in dose could be out of date or miss a recent bolus; fixed. The second found one way round those checks, through External Insulin; fixed. I read that last fix myself; it had no separate review.
- The code that reads recent boluses and the pump for the last check has no direct test. The rules it uses do.

## Noticed, not filed
- With old glucose, "Use 4 U" still shows, but tapping it only repeats that the glucose is old.
- The forecast graph's code is still in the app, unused, to keep updates from Trio easy to merge.
- While a pump bolus is running, its progress card replaces the button, so carbs can't be logged alone unless you clear the bolus.
- "Glucose data is stale" can appear after a dose was given. It did before this change too.

## Migrations
None.
