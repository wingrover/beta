# Beta Bolus watch app

A Connect IQ app for the Forerunner 955. **At this stage it is a link test only and cannot give insulin.** It asks Beta for its status over Bluetooth and shows how long the answer took.

## Build

You need:

| What | Where `build.sh` looks | Override |
|---|---|---|
| Connect IQ SDK, with the `fr955` device files | `~/.local/share/connectiq/sdk` | `CIQ_SDK` |
| Java | `~/.local/share/connectiq/jdk` | `CIQ_JAVA` |
| Garmin developer key | `~/.config/connectiq/developer_key.der` | `CIQ_KEY` |

The key signs the app. Never commit it.

```
Garmin/build.sh
```

This makes `Garmin/BolusApp/bin/BolusApp.prg`.

## Install on the watch

This is a private install; nothing goes to the Connect IQ store.

1. Plug the watch into a computer over USB. A Mac needs an MTP app to see its files.
2. Copy `BolusApp.prg` into `GARMIN/APPS` on the watch.
3. Unplug it. "Beta Bolus" is in the list you get by pressing START.

The phone needs a Beta build that includes this app's support, with the watch added in Beta's Garmin settings.

## Link test

1. Open Beta once, then lock the phone. Don't swipe Beta away: iOS won't wake an app that was force-closed.
2. On the watch, open Beta Bolus. It asks once by itself. Hold UP and choose yes to set the counts to zero, then close it.
3. Leave the phone locked in a pocket for 2 hours.
4. Ask 10 times, a few minutes apart. Opening the app counts as one ask; so does each press of START.

**Pass: the screen says "10/10 current".** That counts answers that came within 10 seconds and carried glucose no more than 10 minutes old. "Answered" underneath also includes answers with old or no glucose, so if it is higher than "current", the link worked but the glucose wasn't fresh.

Anything less than 10/10 current is a fail. Note both counts, the slowest reply and any message in red or orange. Counts are kept when the app closes.

Then check Beta's log for an app start during the 2 hours. If there isn't one, Beta stayed in memory the whole time, and the pass doesn't show that iOS can relaunch it for a watch message.
