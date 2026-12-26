# Home Screen carb widget

**Change:** a Home Screen widget that shows glucose and logs carbs in two taps without opening Beta. Approved by Ben 2026-12-22.

```
 7.8 ↗  +0.3 mmol/L        4 min ago
 [ 15 g ] [ 30 g ] [ 45 g ] [ 60 g ]
 [            Log 30 g            ]         → "Logged 30 g at 14:05"
```

## Safety rules

- It never suggests or delivers a bolus.
- Two taps: choose, then "Log X g". A choice lasts 10 seconds, judged at the moment of the tap, inside the intent.
- The Log button carries the one-time id of the choice it shows. Late, repeated or out-of-date taps log nothing.
- The choice is claimed under a lock before anything is awaited, so a double tap logs once.
- The live max carbs setting is enforced at save time: over the limit is refused, not trimmed.
- "Logged" appears only after Core Data has saved. `CarbsStorage.storeCarbs` used to swallow save errors; it now throws. The meal screen stops before the bolus if its carbs could not be saved.
- If Beta dies mid-save the widget says "may not be logged. Check Beta".
- The phone must be unlocked (`requiresLocalDeviceAuthentication`), and the intents are hidden from Shortcuts.

## How it works

- Choosing an amount is a plain `AppIntent`, run in the widget extension. As a `LiveActivityIntent` it waited for Beta to wake, about 5 seconds on Ben's phone, which used up half of the 10.
- "Log" is a `LiveActivityIntent`, compiled into both targets; Apple documents that iOS runs these in the app's process, launching it if needed.
- The extension writes only the selection and the app writes everything else, so neither can undo the other.
- A cold launch waits on `AppReadiness` (Core Data and services started, 20 s limit). A save may not begin more than 25 s after the tap, so carbs never arrive late.
- `CarbWidgetSnapshotWriter` writes glucose, units, colours and max carbs to the app group on each glucose or settings change. It does not depend on the Live Activity or on a loop having run.
- Glucose over 10 minutes old is grey, marked stale, and has no arrow, even if Beta is not running. Carbs can still be logged.

## Out of scope

Custom amounts (−/+ removed by Ben 2026-12-22: too slow to be useful; log other amounts in Beta), bolus, fat/protein, Lock Screen widgets, editable presets. The bolusing Meal widget on `quick-meal` is untouched and not included.

## One-time setup

The `.LiveActivity` identifier needs the Trio app group: Add Identifiers, tick the group on developer.apple.com, Create Certificates.
