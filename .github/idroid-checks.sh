#!/bin/bash
# Run in the Darwin guest, or under the QA lock on a Mac. Never launch the app.
set -euo pipefail
cd "$(dirname "$0")/.."
export GOWORK=off GOTOOLCHAIN=local MACOSX_DEPLOYMENT_TARGET=27.0
GO_EXECUTABLE="$(command -v go)"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export GO_EXECUTABLE SDKROOT
go version
xcode_version="$(xcodebuild -version)"
printf '%s\n' "$xcode_version"
if [[ "$PWD" == /work/workspace ]]; then
    printf '%s\n' "$xcode_version" | grep -Fx 'Build version 27C47'
else
    printf '%s\n' "$xcode_version" | grep -Eq '^Build version (27B52|27C47)$'
fi
/usr/bin/python3 -c 'import sqlite3, zoneinfo'

mkdir -p .local/idroid
run="$(mktemp -d "$PWD/.local/idroid/run.XXXXXX")"
derived="$PWD/.build/native-overview"
app="$derived/Build/Products/Debug/NestSaldo QA.app"
if [[ "$PWD" != /work/workspace ]]; then
    : "${NESTSALDO_QA_RUN_OWNER:?Run under scripts/qa/native-overview-qa-process.swift lock}"
    if [[ -d "$app" ]]; then
        scripts/qa/native-overview-qa-process.swift idle "$app"
    fi
fi
echo "Synthetic bridge fixtures: $run"
time xcodebuild -quiet -project macOS/NestSaldo.xcodeproj -scheme 'NestSaldo QA' \
    -configuration Debug -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO build
plist="$app/Contents/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = com.mnemosynelab.nestsaldo.qa
for key in CFBundleExecutable CFBundleDisplayName; do
    test "$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist")" = 'NestSaldo QA'
done
test "$(xcrun lipo -archs "$app/Contents/MacOS/NestSaldo QA")" = arm64
export NESTSALDO_BRIDGE_ARCHIVE="$derived/Build/Intermediates.noindex/NestSaldo.build/Debug/NestSaldo.build/DerivedSources/NestSaldo/libnestsaldo.a"
test "$(xcrun lipo -archs "$NESTSALDO_BRIDGE_ARCHIVE")" = arm64
echo 'QA app and Go archive built (app not launched)'

export NESTSALDO_BRIDGE_SEED="$run/seed"
(cd backend && go build -mod=readonly -o "$NESTSALDO_BRIDGE_SEED" ./cmd/native-overview-qa-seed)
for scenario in complete partial empty; do
    "$NESTSALDO_BRIDGE_SEED" -dir "$run/$scenario" -scenario "$scenario" > "$run/$scenario.json"
done
time scripts/tests/test-native-bridge "$run" "$run/build"
time scripts/tests/test-native-overview-parity
for suite in wealth-reports accounts activity investments maintenance wealth-history asset-changes return-analysis directory local-data preferences themes external-mcp; do
    time scripts/tests/test-native-management-client "$suite"
done

time scripts/tests/test-native-catalog
for check in AssetTreemapChecks AssetStructureChecks; do
    swiftc macOS/NestSaldo/AssetTreemapLayout.swift macOS/NestSaldo/AssetStructureData.swift \
        "macOS/Checks/$check.swift" -o "$run/$check"
    "$run/$check"
done
for check in LedgerClockDialChecks LedgerDateRangeChecks; do
    swiftc macOS/NestSaldo/Components/Inputs/InputModels.swift "macOS/Checks/$check.swift" -o "$run/$check"
    "$run/$check"
done

# The header invalidation regression skips itself on other platforms.
test "$(uname -s)-$(uname -m)" = Darwin-arm64
time python3 scripts/tests/test-macos-build-cache.py -v 2>&1 | tee "$run/cache.log"
grep -Fx OK "$run/cache.log"
echo 'Standalone checks complete. Hosted XCTest and GUI tests NOT RUN.'
