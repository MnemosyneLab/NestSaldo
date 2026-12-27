#!/bin/bash
# Run in the Darwin guest, or under the QA lock on a Mac. Never launch the app.
set -euo pipefail
cd "$(dirname "$0")/.."
export GOWORK=off GOTOOLCHAIN=local MACOSX_DEPLOYMENT_TARGET=27.0
if [[ "$PWD" == /work/workspace ]]; then
    /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -license accept >/dev/null 2>&1 || true
fi
GO_EXECUTABLE="$(command -v go)"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export GO_EXECUTABLE SDKROOT

go version
xcode_version="$(xcodebuild -version)"
printf '%s\n' "$xcode_version"
if [[ "$PWD" == /work/workspace ]]; then
    printf '%s\n' "$xcode_version" | grep -Fx 'Build version 27C47'
    (cd backend && go mod verify)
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
xcode_flags=(CODE_SIGNING_ALLOWED=NO)
if [[ "$PWD" == /work/workspace ]]; then
    xcode_flags+=(
        SWIFT_COMPILATION_MODE=wholemodule
        SWIFT_OPTIMIZATION_LEVEL=-Onone
        COMPILER_INDEX_STORE_ENABLE=NO
    )
fi
time xcodebuild -quiet -project macOS/NestSaldo.xcodeproj -scheme 'NestSaldo QA' \
    -configuration Debug -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$derived" "${xcode_flags[@]}" build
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
seed_pids=()
for scenario in complete partial empty; do
    "$NESTSALDO_BRIDGE_SEED" -dir "$run/$scenario" -scenario "$scenario" > "$run/$scenario.json" &
    seed_pids+=("$!")
done
for pid in "${seed_pids[@]}"; do
    wait "$pid"
done

# The header invalidation regression skips itself on other platforms.
test "$(uname -s)-$(uname -m)" = Darwin-arm64

jobs="${IDROID_JOBS:-}"
if [[ -z "$jobs" ]]; then
    cpus="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
    jobs=$((cpus > 4 ? 4 : cpus))
    if [[ "$jobs" -lt 1 ]]; then jobs=1; fi
fi
echo "Running standalone checks with concurrency=$jobs"

# Wave 1 runs overview (warms .build/native-bridge-modules) concurrently with
# independent C bridge, catalog, standalone Swift geometry/input checks and cache regressions.
# Wave 2 runs all 13 management suites concurrently using the warmed SDK module cache.
/usr/bin/python3 - "$run" "$jobs" <<'PY'
from concurrent.futures import ThreadPoolExecutor, as_completed
import os
from pathlib import Path
import subprocess
import sys
import time

run_dir = Path(sys.argv[1])
jobs = int(sys.argv[2])

standalone_swift = (
    "set -euo pipefail\n"
    f'run="{run_dir}"\n'
    "for check in AssetTreemapChecks AssetStructureChecks; do\n"
    '  swiftc macOS/NestSaldo/AssetTreemapLayout.swift macOS/NestSaldo/AssetStructureData.swift "macOS/Checks/$check.swift" -o "$run/$check"\n'
    '  "$run/$check"\n'
    "done\n"
    "for check in LedgerClockDialChecks LedgerDateRangeChecks; do\n"
    '  swiftc macOS/NestSaldo/Components/Inputs/InputModels.swift "macOS/Checks/$check.swift" -o "$run/$check"\n'
    '  "$run/$check"\n'
    "done\n"
)

cache_check = (
    "set -euo pipefail\n"
    f'log="{run_dir}/cache.log"\n'
    'python3 scripts/tests/test-macos-build-cache.py -v 2>&1 | tee "$log"\n'
    'grep -Fx OK "$log"\n'
)

wave1 = [
    ("overview", ["scripts/tests/test-native-overview-parity"]),
    ("build-cache", ["/bin/bash", "-c", cache_check]),
    ("catalog", ["scripts/tests/test-native-catalog"]),
    ("c-bridge+swift-checks", ["/bin/bash", "-c",
        f'set -euo pipefail\nscripts/tests/test-native-bridge "{run_dir}" "{run_dir}/build"\n{standalone_swift}']),
]

# Longest-processing-time first for tightest 4-way packing.
wave2 = [
    (suite, ["scripts/tests/test-native-management-client", suite])
    for suite in (
        "wealth-reports",
        "return-analysis",
        "investments",
        "wealth-history",
        "asset-changes",
        "activity",
        "maintenance",
        "local-data",
        "external-mcp",
        "accounts",
        "preferences",
        "themes",
        "directory",
    )
]

def run_task(name, cmd):
    started = time.monotonic()
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    elapsed = time.monotonic() - started
    return name, proc.returncode, elapsed, proc.stdout

# Use a single worker pool: launch wave1 immediately and enqueue wave2 as soon
# as overview finishes warming .build/native-bridge-modules (no barrier wait on build-cache).
total_start = time.monotonic()
failures = []
wave2_submitted = False
with ThreadPoolExecutor(max_workers=jobs) as pool:
    pending = {pool.submit(run_task, name, cmd): name for name, cmd in wave1}
    while pending:
        done = next(as_completed(pending))
        pending.pop(done)
        name, rc, elapsed, out = done.result()
        status = "PASS" if rc == 0 else f"FAIL({rc})"
        print(f"=== [{status}] {name} ({elapsed:.2f}s) ===", flush=True)
        if out:
            print(out.rstrip(), flush=True)
        if rc != 0:
            failures.append((name, rc))
        if name == "overview" and rc == 0 and not wave2_submitted:
            wave2_submitted = True
            for suite_name, suite_cmd in wave2:
                pending[pool.submit(run_task, suite_name, suite_cmd)] = suite_name

print(f"--- all standalone checks finished in {time.monotonic() - total_start:.2f}s ---", flush=True)
if failures:
    summary = ", ".join(f"{name}={rc}" for name, rc in failures)
    raise SystemExit(f"checks failed: {summary}")
PY

echo 'Standalone checks complete. Hosted XCTest and GUI tests NOT RUN.'
