# Review: bolus from the Garmin watch

**Preview:** the built screens, in Garmin's simulator with made-up numbers: https://specs.homecourt.au/beta/garmin-bolus-app
**Spec:** `docs/plans/2026-12-22-garmin-bolus-design.md` · **Install steps:** `Garmin/README.md`

**No insulin has been given with this code. The dosing app has not run on a real watch, phone or pump.** The Bluetooth link has: 11 out of 11 answers with the phone locked for 2 hours.

This branch is built on the carb widget (#1) and the widget bolus (#2), so it merges after both, and a build of it includes both.

## What changed
- Choose carbs on the watch, see Beta's suggested dose, change it if needed, then UP and START to give it.
- Beta makes every check again before it saves anything. It uses the same dosing code as the widget bolus.
- The watch shows the dose going in, and can stop it.
- If it can't tell what happened, it says "Not sure" and stays locked until Beta answers.

## Install
1. Beta build from this branch, from TestFlight. Do this first: the new watch app can't dose with an older Beta.
2. Then `BolusApp.prg` onto the watch, in `GARMIN/APPS`, replacing the link test.
3. "Allow Bolusing with Shortcuts" on in Beta.

## Checklist: no insulin
- [ ] UP, DOWN, START and BACK all respond. **If they don't, stop: the app needs changing.**
- [ ] 45 g then START shows a dose, with the phone unlocked and then locked.
- [ ] The dose moves in the pump's steps and stops at max bolus.
- [ ] On the confirm screen, START alone does nothing, UP then a 10 second wait cancels, and a swipe does nothing.
- [ ] With "Allow Bolusing with Shortcuts" off, the watch says so.
- [ ] A dose over max IOB is refused, and no carbs are logged.
- [ ] 5 g with the dose at 0 logs 5 g once and gives nothing.
- [ ] With the phone locked in a pocket for 2 hours, glucose shows within 10 seconds, 10 out of 10.

## Checklist: with a small dose you'd be taking anyway
Leave about 15 minutes between doses, or Beta refuses the next one as a recent bolus.
- [ ] Phone in hand: carbs once and the confirmed dose once in Beta's history, and "Delivered" at the true end.
- [ ] The same with the phone locked in a pocket. "Not sure" for a while first is expected.
- [ ] Stop one part way. The watch says "at least", and the pump history has the exact amount.
- [ ] Turn Bluetooth off **on the watch** just after confirming: "Not sure". Turn it back on: it shows what happened, with no second dose.

**After "Not sure", wait for the watch to settle, or one minute, and check the pump history before giving a bolus by hand.** A dose can still start up to about 35 seconds after you press START.

## Decisions made while building
Each one changes or adds to the approved plan. The cost if it's wrong is in brackets.
1. A dose must reach the pump within 25 seconds of Beta accepting it. (Carbs logged without a bolus when the phone is slow.)
2. A message held up for more than 10 seconds is refused. (A slow link refuses a good dose.)
3. The watch uses the widget's dosing checks, which refuse more often: no loop for 15 minutes, a pump command not confirmed, or a recent bolus not yet in the loop's figures. (No watch dose for 10 to 15 minutes after any bolus. This also ties the branch to #2.)
4. If past doses can't be read, as after a phone restart before the first unlock, the answer is "Not sure", not "Not given". (An extra check of the phone.)
5. Offers that take over 25 seconds to work out are dropped. (Ask again.)
6. "Ended early" comes only from the pump's history. Until that arrives, the watch says "Not sure". (Some minutes of "Not sure" after a normal dose with the phone locked.)
7. A dose is matched to the pump's history by size and time, up to 5 seconds after the pump answered. (After a Beta restart mid-dose the window is 2 minutes, so a bolus of the same size given by hand could be read as the watch's.)
8. A stopped dose says "at least", unless it was delivered in full. (Less exact than it could be.)
9. If the pump never answers a dose or a stop, the watch stays locked until Beta restarts. (A restart to unlock.)
10. "Delivered" can rest on Omnipod's time estimate, as on Beta's own screen. (It could show "Delivered" for a dose that was blocked, until the pod reports.)
11. If a dose goes quiet while the pump says it is still going, the watch keeps showing it and stop can be tried again. (It may show "Delivering" a little too long.)
12. Max bolus on the watch is capped at the pump's largest bolus. (None expected.)
13. BACK twice during a dose closes the app and the dose carries on. The approved screen said "keep going". (Someone may close the app by mistake; reopening shows the dose.)

## What the agent verified
- Mac tests on the final code (`014f7a726`): 987 app and 226 algorithm tests pass ([run](https://github.com/wingrover/beta/actions/runs/51882997740)). Linux tests: 442 pass. Watch tests in the simulator: 57 pass.
- Every part was reviewed separately, then the whole branch. No review found a way to dose twice, late or without the checks. The faults they found, mostly in what the watch says was given, are fixed and re-checked, apart from the display limits listed below.
- The last review found that a held-up message could still give a dose after "Not sure", while the user was already giving one by hand. Messages more than 10 seconds late are now refused.
- Security review: nothing high or medium. One low: Beta trusts the watch app by its ID, so a hostile app with the same ID, installed on the paired watch, could ask for doses within Beta's limits.
- The release watch app contains no test code.

## Noticed, not filed
- "Delivered" could show too early if the previous bolus's last progress report arrives late. Display only.
- A suggested dose of 0 doesn't say why.
- The messages carry no version number, so mismatched apps just look silent.

## Migrations
None. A small file of the last day's watch doses is kept on the phone.
