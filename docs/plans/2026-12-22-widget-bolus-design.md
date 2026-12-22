# Widget bolus: design

**Approved by Ben 2026-12-22.**

**Change:** on the medium Home Screen widget, confirming carbs also gives Beta's recommended bolus for them, unless you choose carbs only.

**Why:** a meal is one decision, so it should be one confirm. This replaces the carb widget's rule that it never boluses.

```
 7.8 ↗  +0.3 mmol/L          4 min ago        7.8 ↗  +0.3 mmol/L          4 min ago
 [ 15 g ] [ 30 g ] [ 45 g ] [ 60 g ]    tap    30 g + 3.1 U
           Choose carbs                ────►   [ Log + bolus 3.1 U ]  [ Carbs only ]
                                                         │
                          "Logged 30 g at 14:05. Bolus 3.1 U started."
```

- **Doing nothing cancels.** The offer lasts 30 seconds, then the widget goes back to "Choose carbs".
- **Tapping another amount** drops the old dose and works out a new one.
- **No wait for the dose.** Beta works out all four doses on every new reading, loop, bolus or carb entry, so the button appears at once. It works the dose out again when you confirm. (Changed after approval: the approved version waited for Beta to wake before showing a dose. Same rules, less waiting.)

## Safety rules

1. **You always see the dose before you confirm it.** The button carries the grams and units it shows, and can only give those.
2. **One offer, one dose.** Beta saves the offer as used before doing anything else. A double tap, late tap or restart can't use it again.
3. **Beta works out the dose** with its own calculator, including insulin on board and its limits. The algorithm and the calculator don't change.
4. **Everything is checked again on confirm, before anything is saved:** time limit, glucose no more than 10 minutes old, max carbs, max bolus, max IOB and the recent-bolus check. If one fails, nothing is logged or given, and the widget says why.
5. **If the dose has changed since you saw it,** nothing is given. The widget shows the new dose to confirm.
6. **Missing data means no bolus offer.** Old glucose, no recent loop, no prediction or no known insulin on board leaves carbs only, with the reason.
7. **Carbs save first.** If that fails, no bolus is sent. If the bolus then fails, the widget says "Logged 30 g. Bolus NOT given", because the loop will act on those carbs.
8. **"Not given" is only said when it's certain.** After a pump error or lost contact it says "Bolus not confirmed. Check Beta", stops offering boluses until you open Beta, and never sends a dose again by itself.
9. **The "Allow Bolusing with Shortcuts" setting must be on.** Off means carbs only, on this widget and on the watch.
10. **The phone must be unlocked.** There is no Face ID at the moment of dosing (accepted by Ben 2026-12-22: the widget is only on the unlocked Home Screen).

**Expect some refusals.** The recent-bolus check counts the loop's own small boluses. If they add up to 20% or more of the dose in the last 6 minutes, Beta refuses. The widget checks this before offering, so you see "No bolus: recent bolus" instead of a dose.

**After any bolus you give yourself,** there is no offer for about 10 to 15 minutes. One can reach the pump history late, and the calculator would not know about it. Use Beta's own meal screen in that time.

**A dose can start later than 25 seconds after your tap.** Beta stops itself at 25 seconds, but the Dash driver can then wait 45 more, sometimes longer, to reach the pod. The widget says "may have gone through, check Beta" while it is unsure. **After any "not confirmed" message, wait for the next loop before using the widget to bolus.** In a rare case a bolus confirmed very late would not be counted until then.

## Approaches

| | How | Verdict |
|---|---|---|
| **Dose on the button** | One tap gives both, a second button logs carbs only | **Recommended.** You see the units first |
| Bolus after a countdown | Confirm carbs, then the bolus goes unless you cancel | iOS can suspend Beta mid-countdown, so a dose could go late or not at all |
| Merge `quick-meal` as it is | The October Meal widget | A second widget with older safety rules, plus a lock-screen button and Shortcut you haven't asked for here |

I'd take the dose steps from `quick-meal`, and share one bolus path with the Garmin watch app so the rules can't drift apart.

## Order

`carb-widget` passes its phone checks and merges first. This is built on its own branch, `widget-bolus`.

## Acceptance checks (your phone, TestFlight)

- [ ] Tap 30 g: the dose matches the one Beta's own meal screen recommends for 30 g. Wait 30 seconds: nothing is logged or given.
- [ ] **Carbs only** logs the carbs once and gives no meal bolus.
- [ ] With a small meal you're actually eating, confirm once with a double tap: one carb entry and one bolus in History, both matching the button.
- [ ] With the Shortcuts bolus setting off, no dose is offered.

## Out of scope

- Amounts other than 15/30/45/60 g and editing the dose on the widget (use Beta for both), fat and protein, the small widget, the Lock Screen.
- Could add: a lower maximum bolus for the widget, a stop button while delivering.
