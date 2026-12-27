#!/usr/bin/env bash
# Provision a headless macOS guest on ARM64 Linux using pinned upstream scripts.
# Caches only open-source host tools (ikernel, fwprep, Darwin Go) and Go caches;
# never caches Apple firmware, macOS rootfs or Xcode archives.
set -euo pipefail

ACTION_REPO="https://github.com/owngoal-dev/xcodebuild-linux-action-arm64.git"
ACTION_REV="cdab9a9dba1b7651d394ddbd1918b5661d36f173"
IDROID_REPO="https://github.com/tiann/iDroid.git"
IDROID_REV="5dbe45e0d780b6e2027f61804ce739302540e92c"

XCODE_REPO="owngoal-dev/xcodebuild-linux-action-arm64"
XCODE_TAG="toolchain-xcode-27.3"
XCODE_ASSET="xcode-27.3-trimmed.tar.zst"
XCODE_SHA256="c04a30720cd197c880d288b67346fccc023b634e8106d0053c4f115c22db745d"

GO_VERSION="1.27.4"
GO_DARWIN_URL="https://go.dev/dl/go${GO_VERSION}.darwin-arm64.tar.gz"
GO_DARWIN_SHA256="91a44a2b8a716600ad94a4f143e156116620db8828086a6e3602291be9bd0bb4"

WORK="${IDROID_WORK_DIR:-/tmp/idroid-work}"
CACHE="${IDROID_CACHE_DIR:-/tmp/idroid-cache}"
ACTION_DIR="$WORK/action"
BUILD_DIR="$WORK/build-ikernel"
FW_DIR="$WORK/firmware"
ROOT="$WORK/root"
IKERNEL="$BUILD_DIR/ikernel"
FWPREP="$WORK/fwprep"
TOOLS_CACHE="$CACHE/tools"
GOMOD_CACHE="$CACHE/go-modules"
GOBUILD_CACHE="$CACHE/go-build"
XCODE_ARCHIVE="$WORK/$XCODE_ASSET"
XCODE_STAGE="$WORK/xcode-stage"
GO_TARBALL="$TOOLS_CACHE/go${GO_VERSION}.darwin-arm64.tar.gz"

test "$(uname -s)-$(uname -m)" = Linux-aarch64
grep -Fx "go ${GO_VERSION}" backend/go.mod

mkdir -p "$WORK" "$BUILD_DIR" "$TOOLS_CACHE" "$GOMOD_CACHE" "$GOBUILD_CACHE" "$WORK/go-stage" "$XCODE_STAGE"

# Fetch pinned upstream helper scripts (fwprep patch, firmware fetcher, launchd config, runner).
if [[ ! -d "$ACTION_DIR/.git" ]]; then
    git init -q "$ACTION_DIR"
    git -C "$ACTION_DIR" fetch -q --depth=1 "$ACTION_REPO" "$ACTION_REV"
    git -C "$ACTION_DIR" checkout -q --detach "$ACTION_REV"
    chmod +x "$ACTION_DIR"/scripts/*.sh "$ACTION_DIR"/scripts/*.py "$ACTION_DIR"/patches/*.py
fi

# Reuse cached open-source ikernel + fwprep when available; otherwise build from pinned iDroid.
if [[ -x "$TOOLS_CACHE/ikernel" && -x "$TOOLS_CACHE/fwprep" ]]; then
    echo "[idroid-provision] reusing cached ikernel and fwprep"
    cp -f "$TOOLS_CACHE/ikernel" "$IKERNEL"
    cp -f "$TOOLS_CACHE/fwprep" "$FWPREP"
    if ! command -v zstd >/dev/null 2>&1; then
        sudo apt-get update -qq
        sudo apt-get install -y -qq --no-install-recommends zstd
    fi
else
    echo "[idroid-provision] cache miss: installing build tools and compiling ikernel + fwprep"
    sudo apt-get update -qq
    sudo apt-get install -y -qq --no-install-recommends \
        cmake ninja-build g++ zlib1g-dev zstd unzip curl python3 git

    IDROID_DIR="$WORK/iDroid"
    git init -q "$IDROID_DIR"
    git -C "$IDROID_DIR" fetch -q --depth=1 "$IDROID_REPO" "$IDROID_REV"
    git -C "$IDROID_DIR" checkout -q --detach "$IDROID_REV"

    cmake -S "$IDROID_DIR" -B "$BUILD_DIR" -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo
    cmake --build "$BUILD_DIR" -j"$(nproc)"
    python3 "$ACTION_DIR/patches/fwprep-headless-macos.py" "$IDROID_DIR/tools/fwprep/install.go"
    (cd "$IDROID_DIR/tools/fwprep" && CGO_ENABLED=1 ./with-apfs.sh build -trimpath -o "$FWPREP" .)

    cp -f "$IKERNEL" "$TOOLS_CACHE/ikernel"
    cp -f "$FWPREP" "$TOOLS_CACHE/fwprep"
    rm -rf "$IDROID_DIR"
fi

# Overlap Xcode download+verify+extract and Darwin Go staging with Apple IPSW fetch + fwprep install.
(
    set -euo pipefail
    echo "[idroid-provision] downloading, verifying and extracting ${XCODE_ASSET} in background"
    gh release download "$XCODE_TAG" --repo "$XCODE_REPO" --pattern "$XCODE_ASSET" --output "$XCODE_ARCHIVE"
    printf '%s  %s\n' "$XCODE_SHA256" "$XCODE_ARCHIVE" | sha256sum --check -
    zstd -d -T0 < "$XCODE_ARCHIVE" | tar -xf - -C "$XCODE_STAGE"
    rm -f "$XCODE_ARCHIVE"
    echo "[idroid-provision] ${XCODE_ASSET} verified and staged"
) &
xcode_pid=$!

(
    set -euo pipefail
    if [[ ! -s "$GO_TARBALL" ]]; then
        echo "[idroid-provision] downloading Darwin Go ${GO_VERSION} in background"
        curl -fsSL "$GO_DARWIN_URL" -o "${GO_TARBALL}.tmp"
        mv -f "${GO_TARBALL}.tmp" "$GO_TARBALL"
    fi
    printf '%s  %s\n' "$GO_DARWIN_SHA256" "$GO_TARBALL" | sha256sum --check -
    tar -xzf "$GO_TARBALL" -C "$WORK/go-stage"
    if [[ "${GOMOD_CACHE_HIT:-false}" != "true" ]]; then
        echo "[idroid-provision] downloading Go modules into shared cache"
        export GOMODCACHE="$GOMOD_CACHE"
        cd backend
        go mod download
        go mod verify
        git diff --exit-code -- go.mod go.sum
    fi
    echo "[idroid-provision] Darwin Go and module cache ready"
) &
go_pid=$!

echo "[idroid-provision] fetching macOS firmware and installing headless rootfs"
python3 "$ACTION_DIR/scripts/fetch-macos-firmware.py" --out "$FW_DIR"
mkdir -p "$ROOT"
IDROID_HEADLESS_MACOS=1 "$FWPREP" install \
    -firmware "$FW_DIR" \
    -root "$ROOT" \
    -ikernel "$IKERNEL" \
    -device MacBookAir10,1
rm -rf "$FW_DIR" "$ROOT/System/Library/Templates"
"$ACTION_DIR/scripts/configure-headless-launchd.sh" "$ROOT"
mkdir -p "$ROOT/work" "$ROOT/private/tmp" "$ROOT/private/var/db" \
    "$ROOT/Library/Preferences" "$ROOT/var/root/Library/Preferences"

wait "$xcode_pid"
wait "$go_pid"

echo "[idroid-provision] moving staged Xcode into guest rootfs"
mkdir -p "$ROOT/Applications" "$ROOT/Library"
mv "$XCODE_STAGE/Applications/Xcode.app" "$ROOT/Applications/Xcode.app"
if [[ -d "$XCODE_STAGE/Library" ]]; then
    cp -alf "$XCODE_STAGE/Library/." "$ROOT/Library/"
fi
rm -rf "$XCODE_STAGE"
ln -sfn /Applications/Xcode.app/Contents/Developer "$ROOT/private/var/db/xcode_select_link"

mv "$WORK/go-stage/go" "$ROOT/work/go"
mkdir -p "$ROOT/work/workspace" "$ROOT/work/modules" "$ROOT/work/go-cache"
sudo mount --bind "$GITHUB_WORKSPACE" "$ROOT/work/workspace"
sudo mount --bind "$GOMOD_CACHE" "$ROOT/work/modules"
sudo mount --bind "$GOBUILD_CACHE" "$ROOT/work/go-cache"

{
    echo "root=$ROOT"
    echo "ikernel=$IKERNEL"
    echo "runner=$ACTION_DIR/scripts/run-xcodebuild-linux.sh"
} >> "$GITHUB_OUTPUT"
