#!/usr/bin/env bash
# Runs inside the container that build.sh starts. It starts Garmin's simulator on a screen nobody sees.
#   in-simulator.sh tests     runs the unit tests in /out/tests.prg
#   in-simulator.sh screens   takes a picture of each screen of /out/simulator.prg
set -euo pipefail

export HOME=/home/sim DISPLAY=:9 PATH="/ciq/jdk/bin:$PATH"
mkdir -p "$HOME/.Garmin/ConnectIQ"
cp -r /ciq/Devices /ciq/Fonts "$HOME/.Garmin/ConnectIQ/"

Xvfb :9 -screen 0 1000x700x24 >/dev/null 2>&1 &
sleep 1
openbox >/dev/null 2>&1 &
/ciq/sdk/bin/simulator >/dev/null 2>&1 &
until xdotool search --name "CIQ Simulator" >/dev/null 2>&1; do sleep 0.5; done
sleep 3

if [[ "$1" == tests ]]; then
    # monkeydo exits with 1 even when every test passes, so the summary it prints decides.
    timeout 120 bash /ciq/sdk/bin/monkeydo /out/tests.prg fr955 -t > /out/tests.log 2>&1 || true
    cat /out/tests.log
    grep -Eq '^PASSED \(passed=[1-9][0-9]*, failed=0, errors=0\)' /out/tests.log
    exit
fi

# The app prints "SCREEN name" as it shows each one, and "SCREENS DONE" at the end.
log=/out/screens.log
: > "$log"
timeout 150 stdbuf -oL bash /ciq/sdk/bin/monkeydo /out/simulator.prg fr955 > "$log" 2>&1 &
taken=0
until grep -q "SCREENS DONE" "$log"; do
    kill -0 $! 2>/dev/null || { cat "$log"; exit 1; }
    name=$(sed -n 's/^SCREEN //p' "$log" | sed -n "$((taken + 1))p")
    if [[ -z "$name" ]]; then sleep 0.1; continue; fi
    sleep 0.4 # let it be drawn
    # The watch face within the simulator's window, a pixel for a pixel.
    import -window root -crop 260x260+570+198 +repage "/out/screens/$name.png"
    taken=$((taken + 1))
done
echo "$taken screens"
