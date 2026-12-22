#!/usr/bin/env bash
# Builds the watch app to Garmin/BolusApp/bin/BolusApp.prg. Exits non-zero on any error.
set -euo pipefail

sdk="${CIQ_SDK:-$HOME/.local/share/connectiq/sdk}"
java_bin="${CIQ_JAVA:-$HOME/.local/share/connectiq/jdk}/bin"
key="${CIQ_KEY:-$HOME/.config/connectiq/developer_key.der}"

fail() { echo "build.sh: $1" >&2; exit 1; }

[[ -f "$sdk/bin/monkeyc" ]] || fail "no Connect IQ SDK at $sdk (set CIQ_SDK)"
[[ -x "$java_bin/java" ]] || fail "no Java at $java_bin (set CIQ_JAVA)"
[[ -f "$key" ]] || fail "no developer key at $key (set CIQ_KEY)"

export PATH="$java_bin:$PATH"
cd "$(dirname "${BASH_SOURCE[0]}")/BolusApp"
out=bin/BolusApp.prg

# Remove the last build first, so a failed one can't leave an old app looking new.
rm -f "$out"
mkdir -p bin
# -w shows warnings, -l 1 turns on type checking.
bash "$sdk/bin/monkeyc" -f monkey.jungle -d fr955 -o "$out" -y "$key" -w -l 1
[[ -s "$out" ]] || fail "the compiler finished without making $out"
echo "Built $PWD/$out"
