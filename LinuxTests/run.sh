#!/usr/bin/env bash
# Runs the insulin algorithm, carb widget, watch bolus and meal screen rule tests on Linux, no Mac or Xcode needed.
# It cannot compile the app itself: screens, Core Data, pump and CGM code need Xcode.
#
#   LinuxTests/run.sh              all tests
#   LinuxTests/run.sh --filter IobGenerateTests
#
# The app's own files are copied to a temporary folder and tested there, with the
# Apple-only imports and the widget's live wiring left out. The app's source is never changed.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

# The algorithm's file list comes from AlgorithmPackage/Package.swift, so it can't drift.
names() { sed -n "/^let $1 = \[/,/^\]/s/^ *\"\(.*\)\",\{0,1\}$/\1/p" "$repo/AlgorithmPackage/Package.swift"; }
files=(
    APS/OpenAPSSwift
    APS/Extensions/DecimalExtensions.swift
    Models/CarbWidget.swift
    Models/QuickMeal.swift
    Application/AppReadiness.swift
    Shortcuts/CarbWidget/CarbWidgetLogger.swift
    Services/WatchBolus/WatchBolusMessage.swift
    Services/WatchBolus/WatchBolusLedger.swift
    Services/WatchBolus/WatchBolusService.swift
    Services/WatchBolus/WatchBolusHelpers.swift
    Services/BolusSafety/BolusOffer.swift
)
for name in $(names algorithmModels); do files+=("Models/$name.swift"); done
for name in $(names algorithmHelpers); do files+=("Helpers/$name.swift"); done

mkdir -p "$stage/Sources" "$stage/Tests"
(cd "$repo/Trio/Sources" && cp -r --parents "${files[@]}" "$stage/Sources/")
find "$stage/Sources" -name '*.swift' -exec sed -i -E '/^import (CoreGraphics|WidgetKit)$/d' {} +
# The live wiring to settings, storage and WidgetKit can only be compiled by Xcode.
sed -i '/^extension CarbWidgetLogger {$/,/^}$/d' "$stage/Sources/Shortcuts/CarbWidget/CarbWidgetLogger.swift"
cp "$repo/LinuxTests/LinuxShims.swift" "$stage/Sources/"
cp "$repo/LinuxTests/Package.swift" "$stage/"
cp -r "$repo/TrioTests/OpenAPSSwiftTests" "$repo/TrioTests/CarbWidgetTests.swift" \
    "$repo/TrioTests/WatchBolusTests.swift" \
    "$repo/TrioTests/BolusOfferTests.swift" \
    "$repo/TrioTests/QuickMealTests.swift" "$stage/Tests/"

docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$stage:/work" -w /work \
    swift:6.2 swift test "$@"
