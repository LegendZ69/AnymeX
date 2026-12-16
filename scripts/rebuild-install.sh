#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:${HOME}/.cargo/bin:${HOME}/.local/bin:${HOME}/development/flutter/bin:${PATH:-/usr/bin:/bin:/usr/sbin:/sbin}"

APP_NAME="Better AnymeX"
INSTALL_DIR="/Applications"
SYNC_UPSTREAM=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sync-upstream) SYNC_UPSTREAM=1; shift ;;
    --app-name) APP_NAME="$2"; shift 2 ;;
    --install-dir) INSTALL_DIR="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)"
cd "$REPO_ROOT"

if [[ "$SYNC_UPSTREAM" -eq 1 ]] && git remote get-url upstream >/dev/null 2>&1; then
  echo "==> Fetching upstream/main..."
  git fetch upstream --tags
  git merge --no-edit upstream/main
fi

COMMIT="$(git rev-parse HEAD)"
SHORT_COMMIT="$(git rev-parse --short=7 HEAD)"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
UPSTREAM_BASE="$(git merge-base HEAD upstream/main 2>/dev/null || true)"
BUILD_REPO="$(git remote get-url origin 2>/dev/null | sed -E 's#.*github\.com[:/]([^/]+/[^/.]+)(\.git)?#\1#' || echo "LegendZ69/AnymeX")"
if [[ -z "$BUILD_REPO" || "$BUILD_REPO" == *" "* ]]; then
  BUILD_REPO="LegendZ69/AnymeX"
fi

echo "==> Building ${APP_NAME} (${SHORT_COMMIT} on ${BRANCH})..."

# Build native Koharu Rust bridge dylib if present
if [[ -f "$REPO_ROOT/rust/koharu_bridge/Cargo.toml" ]]; then
  echo "==> Building native Koharu bridge (libkoharu_bridge.dylib)..."
  cargo build --release --manifest-path "$REPO_ROOT/rust/koharu_bridge/Cargo.toml"
fi

flutter pub get
flutter build macos --release \
  --dart-define=GIT_COMMIT="$COMMIT" \
  --dart-define=GIT_BRANCH="$BRANCH" \
  --dart-define=BUILD_REPO="$BUILD_REPO" \
  --dart-define=UPSTREAM_BASE_COMMIT="$UPSTREAM_BASE" \
  --dart-define=ANYMEX_WORKSPACE_DIR="$REPO_ROOT"

BUILT_APP="$(find build/macos/Build/Products/Release -maxdepth 1 -name '*.app' | head -n 1)"
if [[ -z "$BUILT_APP" ]]; then
  echo "Error: no built .app bundle found" >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d "${INSTALL_DIR}/.anymex-install.XXXXXX" 2>/dev/null || mktemp -d "${TMPDIR:-/tmp}/anymex-install.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
STAGED_APP="${STAGE_DIR}/${APP_NAME}.app"

if ! cp -cR "$BUILT_APP" "$STAGED_APP" 2>/dev/null; then
  rm -rf "$STAGED_APP"
  ditto "$BUILT_APP" "$STAGED_APP"
fi

# Bundle libkoharu_bridge.dylib into Frameworks if compiled
DYLIB_PATH="$REPO_ROOT/rust/koharu_bridge/target/release/libkoharu_bridge.dylib"
if [[ -f "$DYLIB_PATH" ]]; then
  mkdir -p "${STAGED_APP}/Contents/Frameworks"
  cp -f "$DYLIB_PATH" "${STAGED_APP}/Contents/Frameworks/libkoharu_bridge.dylib"
  install_name_tool -id "@rpath/libkoharu_bridge.dylib" "${STAGED_APP}/Contents/Frameworks/libkoharu_bridge.dylib" 2>/dev/null || true
fi

# Set display name to Better AnymeX while keeping com.ryan.anymex bundle ID so user data is shared
PLIST="${STAGED_APP}/Contents/Info.plist"
if /usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$PLIST" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName ${APP_NAME}" "$PLIST"
else
  /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string ${APP_NAME}" "$PLIST"
fi

echo "==> Ad-hoc codesigning ${APP_NAME}.app..."
codesign --force --deep --sign - "$STAGED_APP"

DEST_APP="${INSTALL_DIR}/${APP_NAME}.app"
echo "==> Installing to ${DEST_APP}..."
SWAPPED=0
if [[ -e "$DEST_APP" ]]; then
  SWAP_RES="$(/usr/bin/osascript -l JavaScript -e 'function run(a){ObjC.import("stdio");return $.renamex_np(a[0],a[1],2)===0?"ok":"err";}' "$STAGED_APP" "$DEST_APP" 2>/dev/null || true)"
  if [[ "$SWAP_RES" == "ok" ]]; then
    SWAPPED=1
  fi
fi
if [[ "$SWAPPED" -eq 0 ]]; then
  BACKUP_APP="${STAGE_DIR}/previous.app"
  [[ -e "$DEST_APP" ]] && mv "$DEST_APP" "$BACKUP_APP"
  if ! mv "$STAGED_APP" "$DEST_APP"; then
    [[ -e "$BACKUP_APP" ]] && mv "$BACKUP_APP" "$DEST_APP" || true
    echo "Error: failed to install ${DEST_APP}" >&2
    exit 1
  fi
fi

xattr -dr com.apple.quarantine "$DEST_APP" 2>/dev/null || true
touch "$DEST_APP" 2>/dev/null || true
echo "==> Installed ${DEST_APP} (${SHORT_COMMIT} on ${BRANCH})"
