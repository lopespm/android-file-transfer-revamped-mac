#!/bin/bash
# Build (and usually launch) Android File Transfer Revamped.
#
#   ./scripts/run.sh            build + launch (real device mode)
#   ./scripts/run.sh demo       build + launch with a simulated device
#   ./scripts/run.sh build      build only, don't launch
#   ./scripts/run.sh build demo build only, demo configuration
#   ./scripts/run.sh test       run the unit tests
#   ./scripts/run.sh clean      remove the build/ directory
#   ./scripts/run.sh release    build + launch a Release build
#   ./scripts/run.sh release demo
#
# Demo mode is opt-in only: it passes --demo to the app, which swaps in
# an in-memory FakeTransport instead of the real MTP transport.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
DERIVED_DATA="$ROOT/build/DerivedData"

usage() {
    sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
    exit "${1:-0}"
}

MODE="debug"
ACTION="run"
DEMO=0

for arg in "$@"; do
    case "$arg" in
        -h|--help) usage 0 ;;
        demo|--demo|-d) DEMO=1 ;;
        build|run|test|clean) ACTION="$arg" ;;
        debug|release) MODE="$arg" ;;
        *) echo "Unknown argument: $arg" >&2; usage 1 ;;
    esac
done

if [ "$ACTION" = "clean" ]; then
    rm -rf "$ROOT/build"
    echo "Removed $ROOT/build"
    exit 0
fi

# The Xcode project is generated from project.yml; regenerate it so edits
# to project.yml always take effect. Fall back to the checked-in project
# if xcodegen isn't installed.
if command -v xcodegen >/dev/null 2>&1; then
    xcodegen generate >/dev/null
else
    echo "Warning: xcodegen not found, using existing .xcodeproj" >&2
    echo "         (install it with: brew install xcodegen)" >&2
fi

# The app links against vendored libmtp/libusb dylibs. Fetch them if a
# fresh checkout is missing them (requires Homebrew).
if [ ! -f Vendor/libmtp.9.dylib ] || [ ! -f Vendor/libusb-1.0.0.dylib ]; then
    echo "Vendored dylibs missing, fetching from Homebrew..."
    ./scripts/vendor-libs.sh
fi

# xcodebuild writes products to "Debug"/"Release" (capitalized), which
# matters on case-sensitive filesystems.
case "$MODE" in
    debug)   PRODUCTS_DIR="Debug" ;;
    release) PRODUCTS_DIR="Release" ;;
esac
SCHEME="AndroidFileTransferRevamped"
PROJECT="$SCHEME.xcodeproj"
APP_NAME="Android File Transfer Revamped"
APP="$DERIVED_DATA/Build/Products/$PRODUCTS_DIR/$APP_NAME.app"

if [ "$ACTION" = "test" ]; then
    bash scripts/tests/transfer-safety.sh
    xcodebuild test -project "$PROJECT" -scheme "$SCHEME" \
        -configuration "$PRODUCTS_DIR" -derivedDataPath "$DERIVED_DATA"
    exit 0
fi

xcodebuild build -project "$PROJECT" -scheme "$SCHEME" \
    -configuration "$PRODUCTS_DIR" -derivedDataPath "$DERIVED_DATA"

if [ "$ACTION" = "build" ]; then
    echo "Built: $APP"
    exit 0
fi

# Stop any previous instance so the relaunch uses the new build.
for pid in $(pgrep -f "^/.*/$APP_NAME\.app/Contents/MacOS/$SCHEME( |$)" 2>/dev/null || true); do
    kill "$pid" 2>/dev/null || true
done
sleep 1

if [ "$DEMO" = 1 ]; then
    echo "Launching in DEMO mode (simulated device)..."
    open "$APP" --args --demo
else
    echo "Launching (real device mode)..."
    open "$APP"
fi
