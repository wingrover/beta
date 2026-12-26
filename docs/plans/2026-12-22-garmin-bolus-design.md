# Garmin bolus app: design

**Change:** a small app on the Forerunner 955 that takes carbs, shows Beta's suggested dose, and gives the bolus through Beta without touching the phone.

**Why:** a ten-second check on the phone turns into ten minutes of something else.

**Screens (the visual target):** https://specs.homecourt.au/beta/garmin-bolus-screens. Flow A, "carbs first", picked by the owner 2026-12-22.

```
WATCH                              BETA (phone, over the Garmin Bluetooth link)
open app        ── status ──────►  glucose, age, IOB, step size, limits
choose 45 g     ── 45 g ────────►  works out the dose
see 4.2 U       ◄─ offer #7F3A ──  one-time offer, good for 60 seconds
adjust, UP, START
                ── #7F3A, 45 g, 4.2 U ─►  1. use up the offer
                                          2. run every safety check
                                          3. save the carbs
                                          4. send the bolus to the pump
delivering      ◄─ progress ─────  until the pump reports it finished
```

## Safety rules

The watch only asks. Beta decides, and checks everything again at the last step.

1. **One offer, one dose.** Each offer works once, within 60 seconds by Beta's clock. A repeated, late or queued message does nothing. Beta saves the offer as used before anything else, so a restart can't reuse it.
2. **Checks run before anything is saved:** max bolus, max IOB, max carbs, the recent-bolus check, and glucose under 10 minutes old. If one fails, no carbs are logged and nothing is given.
3. **Missing data means no suggestion.** The Apple Watch code assumes 54 mg/dL when the prediction is missing; this doesn't.
4. **"Not given" is only said when it's certain.** If the pump errors or contact is lost, the watch says "Not sure" and locks bolusing until Beta reports what happened to that offer. It never sends a dose again by itself.
5. **Two buttons to confirm,** UP then START, within 10 seconds.
6. **If carbs save but the bolus fails,** the watch says so in those words, because the loop will act on those carbs.
7. **The existing "Allow Bolusing with Shortcuts" setting must be on.** Turning it off also turns off the watch.

The recent-bolus check counts the loop's own small boluses. If they add up to 20% or more of your dose in the last 6 minutes, Beta refuses. Expect to see this sometimes; the watch will say why.

## Changes since the mockups

- **BACK while delivering asks "Stop it?"** instead of stopping at once. Otherwise you couldn't leave the app without cutting the dose short.
- **Doses move in the pump's own steps,** not a fixed 0.1 U.
- **A dose of 0 logs carbs only,** and the confirm screen says "no bolus".

## Approaches

| | How | Verdict |
|---|---|---|
| **Straight to Beta** | Bluetooth, using the Garmin link Beta already has | **Chosen.** No server, and Beta can answer |
| Through a server | Watch → internet → Apple push → Beta (the August plan) | Kept as the fallback if test 1 fails |
| Through Nightscout | Carbs only, picked up on a later loop | Can't bolus |

The watch app lives in Beta's repo, in a new `Garmin/` folder, so both sides of the conversation change together. The dose steps are adapted from `quick-meal`, which isn't merged. This branch starts from `carb-widget` because it needs that branch's fix for carb saves failing silently, so `carb-widget` merges first.

## Build order

1. **Link test, no insulin.** The watch app asks for status and shows the reply. **If a locked phone doesn't answer reliably, I stop and come back to you.** Garmin's guide says iOS can wake Beta for this, but developers report iPhone apps going quiet after an hour or two.
2. **Beta's side,** with tests for every safety rule.
3. **The watch screens,** first against a pretend Beta that can't reach the pump.
4. **Joined up,** and tested by you with a small dose you'd be taking anyway.

## Acceptance checks

These run on your watch and phone, since there's no web preview for this.

- [ ] With the phone locked in a pocket for 2 hours, the app shows current glucose within 10 seconds, 10 times out of 10.
- [ ] A 45 g entry logs 45 g once and gives the confirmed dose once, and both appear in Beta's history.
- [ ] Bluetooth switched off just after confirming shows "Not sure". Switching it back on shows what really happened, with no second dose.
- [ ] A dose over max IOB is refused, and no carbs are logged.

## What I'll need from you

- A free Garmin developer login, to download the 955's build files and install the app privately on your watch.
- A new TestFlight build of Beta.

## Out of scope

- The watch face (next, with its own spec).
- Removing the Apple Watch app (separate small change after `carb-widget` merges).
- Fat and protein, backdated carbs, temp targets and overrides.
- Could add: a PIN on the watch app, a lower max bolus for the watch, carb presets, a shortcut button if the 955 allows one for this kind of app.
