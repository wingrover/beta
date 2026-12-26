# Beta Bolus watch app

A Connect IQ app for the Forerunner 955. You choose the carbs, Beta on your phone works out a dose, and you confirm it on the watch. Beta then logs the carbs and gives the bolus.

**It can give insulin. It has not been tested with insulin yet**, only in Garmin's simulator with a pretend Beta.

## What it does

The watch only asks. Beta makes every safety check, and can say no.

1. **Open it.** It shows your glucose, or says why you can't dose right now.
2. **Choose the carbs** with UP and DOWN, 5 g at a time. Hold to go faster. 0 g asks for a correction.
3. **START** gets Beta's suggested dose. UP and DOWN change it. A dose of 0 logs the carbs only.
4. **START** again, then **UP, then START** to give it. That screen cancels itself after 10 seconds.
5. **Watch it go in.** BACK asks "Stop it?": START stops it, BACK closes the app and the dose carries on.

Only the buttons work. Touching the screen does nothing.

A swipe right looks like BACK to an app, except that the button never goes down. So the app counts only buttons going down. The simulator reports those; a real 955 hasn't been checked. **If no button does anything on your watch, this is why**, and the app needs changing. BACK won't close it either.

A dose is sent once and never again by itself. If the watch can't tell what happened, it says **"Not sure"** and won't start another dose:

| It says | What to do |
|---|---|
| Beta hasn't confirmed it, or stopped answering | The dose may still be on its way or going in. Beta ignores a message delayed by more than about 10 seconds. **Before giving a bolus by hand, wait until the watch shows what happened, or for one minute, then look at the pump history in Beta.** The watch keeps asking, and stays locked until Beta answers, even if you close the app |
| Beta can't tell if it was given | Wait one minute, then look at the pump history in Beta before giving a bolus by hand. Press START to say you've checked |

"At least 1.8 of 4.2 U" means that more may have gone in.

After any bolus, Beta refuses another from the watch for about 10 to 15 minutes. It waits until the loop has counted the first one.

**"No phone"** means that no dose was sent. START tries again.

## Build

You need:

| What | Where `build.sh` looks | Override |
|---|---|---|
| Connect IQ SDK | `~/.local/share/connectiq/sdk` | `CIQ_SDK` |
| Java | `~/.local/share/connectiq/jdk` | `CIQ_JAVA` |
| Garmin developer key | `~/.config/connectiq/developer_key.der` | `CIQ_KEY` |
| `fr955` device files and fonts, from Garmin's SDK Manager | `~/.Garmin/ConnectIQ` | `CIQ_DEVICES` (simulator only) |

The key signs the app. Never commit it.

```
Garmin/build.sh
```

This makes `Garmin/BolusApp/bin/BolusApp.prg`. It fails if any test code got into the app.

## Install on the watch

This is a private install; nothing goes to the Connect IQ store.

**Install the new Beta build on your phone first, then this app.** The two must match: with an older Beta or an older watch app, doses may be refused or a delayed one not caught.

1. Plug the watch into a computer over USB. A Mac needs an MTP app to see its files.
2. Copy `BolusApp.prg` into `GARMIN/APPS` on the watch. Don't copy anything from `bin/simulator`.
3. Unplug it. "Beta Bolus" is in the list you get by pressing START.

On the phone you need:

- a Beta build that includes this app's support, with the watch added in Beta's Garmin settings
- "Allow Bolusing with Shortcuts" turned on in Beta. Turning it off also turns off the watch app
- Beta left running. iOS won't wake an app that was swiped away

## Test

The tests run in Garmin's simulator, inside Docker because it needs a lot of libraries. Make the image once:

```
docker build -t ciq-sim Garmin/test
```

| Command | What it does |
|---|---|
| `Garmin/build.sh test` | Runs the unit tests, then builds the app for the watch. Fails if any test does |
| `Garmin/build.sh screens` | Takes a picture of every screen, into `Garmin/BolusApp/bin/simulator/screens` |

Set `CIQ_IMAGE` if your image has another name.

## Where things are

| File in `BolusApp/source` | Job |
|---|---|
| `Model.mc` | Every decision: what each button and message does, and when time runs out |
| `Words.mc` | Numbers and Beta's reasons as text |
| `Screens.mc` | Draws the state the model is in |
| `Input.mc` | The buttons |
| `Link.mc` | Messages to and from Beta |
| `FakeBeta.mc`, `Tests.mc` | Simulator only |

The messages are listed in `docs/plans/2026-12-22-garmin-bolus-plan.md`. Beta's side is in `Trio/Sources/Services/WatchBolus`.
