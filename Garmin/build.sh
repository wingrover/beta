#!/usr/bin/env bash
# Builds the watch app and tests it. Exits non-zero on any error.
#   build.sh           builds the app for the watch: Garmin/BolusApp/bin/BolusApp.prg
#   build.sh test      runs the unit tests in Garmin's simulator, then builds the app for the watch
#   build.sh screens   takes a picture of every screen, into Garmin/BolusApp/bin/simulator/screens
set -euo pipefail

sdk="${CIQ_SDK:-$HOME/.local/share/connectiq/sdk}"
jdk="${CIQ_JAVA:-$HOME/.local/share/connectiq/jdk}"
key="${CIQ_KEY:-$HOME/.config/connectiq/developer_key.der}"
devices="${CIQ_DEVICES:-$HOME/.Garmin/ConnectIQ}"
image="${CIQ_IMAGE:-ciq-sim}"
release=bin/BolusApp.prg

fail() { echo "build.sh: $1" >&2; exit 1; }

cd "$(dirname "${BASH_SOURCE[0]}")/BolusApp"
# Before anything can fail, so that a failed run can't leave an old app looking new.
[[ "${1:-}" == screens ]] || rm -f "$release" "$release.debug.xml"

[[ -f "$sdk/bin/monkeyc" ]] || fail "no Connect IQ SDK at $sdk (set CIQ_SDK)"
[[ -x "$jdk/bin/java" ]] || fail "no Java at $jdk/bin (set CIQ_JAVA)"
[[ -f "$key" ]] || fail "no developer key at $key (set CIQ_KEY)"

export PATH="$jdk/bin:$PATH"

# compile <jungle> <output> [more options]
compile() {
    local jungle=$1 out=$2
    shift 2
    rm -f "$out" "$out.debug.xml"
    mkdir -p "$(dirname "$out")"
    # -w shows warnings, -l 1 turns on type checking.
    bash "$sdk/bin/monkeyc" -f "$jungle" -d fr955 -o "$out" -y "$key" -w -l 1 "$@"
    [[ -s "$out" ]] || fail "the compiler finished without making $out"
}

# FakeBeta holds this text, so an app that contains it has the pretend Beta in it.
marker="PRETEND BETA"
has_test_code() {
    grep -aq "$marker" "$1" || grep -Eq 'FakeBeta|Tests\.mc' "$1.debug.xml"
}

build_for_watch() {
    local out=$release
    compile monkey.jungle "$out" -r
    [[ -s "$out.debug.xml" ]] || fail "no $out.debug.xml, so the app can't be checked for test code"
    if has_test_code "$out"; then
        rm -f "$out"
        fail "test code got into the app for the watch, so it was deleted"
    fi
    echo "Built $PWD/$out, with no test code in it"
}

# simulate tests|screens
simulate() {
    docker image inspect "$image" >/dev/null 2>&1 ||
        fail "no Docker image $image. Make it with: docker build -t $image Garmin/test (or set CIQ_IMAGE)"
    # Only the device files and fonts are lent, because the sign-in token is in the same folder.
    docker run --rm --network none --user "$(id -u):$(id -g)" \
        -v "$sdk:/ciq/sdk:ro" -v "$jdk:/ciq/jdk:ro" \
        -v "$devices/Devices:/ciq/Devices:ro" -v "$devices/Fonts:/ciq/Fonts:ro" \
        -v "$PWD/../test/in-simulator.sh:/in-simulator.sh:ro" -v "$PWD/bin/simulator:/out" \
        --tmpfs /home/sim:mode=1777 --tmpfs /tmp:mode=1777 \
        "$image" bash /in-simulator.sh "$1"
}

case "${1:-}" in
    "")
        build_for_watch
        ;;
    test)
        compile simulator.jungle bin/simulator/tests.prg -t
        simulate tests || fail "tests failed"
        # The check for test code must be able to find some, or passing it would mean nothing.
        compile simulator.jungle bin/simulator/simulator.prg
        has_test_code bin/simulator/simulator.prg || fail "the check for test code doesn't work"
        build_for_watch
        ;;
    screens)
        compile simulator.jungle bin/simulator/simulator.prg
        rm -rf bin/simulator/screens
        mkdir -p bin/simulator/screens
        simulate screens
        echo "Pictures are in $PWD/bin/simulator/screens"
        ;;
    *)
        fail "unknown command $1 (use nothing, test or screens)"
        ;;
esac
