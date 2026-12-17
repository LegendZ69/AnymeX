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

# Build Desktop extension runtime bridge JAR so the installed app and sidecar
# always include our latest runtime fixes (cookies, proxy, page list errors).
DESKTOP_BRIDGE_DIR="$REPO_ROOT/packages/anymex_extension_runtime_bridge/RuntimeBridges/Desktop"
DESKTOP_BRIDGE_JAR="$DESKTOP_BRIDGE_DIR/build/libs/desktop_bridge.jar"
if [[ -d "$DESKTOP_BRIDGE_DIR" ]]; then
  GRADLE_BIN=""
  if command -v gradle >/dev/null 2>&1; then
    GRADLE_BIN="$(command -v gradle)"
  elif [[ -f "$DESKTOP_BRIDGE_DIR/gradle/wrapper/gradle-wrapper.jar" ]]; then
    GRADLE_BIN="bash $DESKTOP_BRIDGE_DIR/gradlew"
  else
    CACHED_GRADLE="$(find "$HOME/.gradle/wrapper/dists" -name gradle -type f 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "$CACHED_GRADLE" ]]; then
      GRADLE_BIN="$CACHED_GRADLE"
    fi
  fi

  _is_supported_bridge_jdk() {
    local home="$1"
    [[ -n "$home" && -x "$home/bin/java" ]] || return 1
    local ver
    ver="$("$home/bin/java" -version 2>&1 | head -n 1 || true)"
    printf '%s\n' "$ver" | grep -Eq '"(17|21)\.0\.[0-9]+"'
  }

  BRIDGE_JAVA_HOME=""
  if _is_supported_bridge_jdk "${JAVA_HOME:-}"; then
    BRIDGE_JAVA_HOME="$JAVA_HOME"
  else
    # Prefer standard 3-part JDK 17/21 installations (e.g. Temurin 17.0.21+9)
    # because Kotlin 2.1.0's JavaVersion.parse rejects 4-part patch versions
    # like 17.0.21.1 or 25.0.5.0.3 shipped by Homebrew.
    for jvm_root in \
      "$HOME/Library/Java/JavaVirtualMachines" \
      "/Library/Java/JavaVirtualMachines"; do
      if [[ -d "$jvm_root" ]]; then
        while IFS= read -r candidate; do
          [[ -z "$candidate" ]] && continue
          if _is_supported_bridge_jdk "$candidate"; then
            BRIDGE_JAVA_HOME="$candidate"
            break 2
          fi
        done < <(find "$jvm_root" -maxdepth 3 -path '*/Contents/Home' -type d 2>/dev/null | sort -rV)
      fi
    done
    if [[ -z "$BRIDGE_JAVA_HOME" ]]; then
      jh17="$(/usr/libexec/java_home -v 17 2>/dev/null || true)"
      if _is_supported_bridge_jdk "$jh17"; then
        BRIDGE_JAVA_HOME="$jh17"
      fi
    fi
    if [[ -z "$BRIDGE_JAVA_HOME" ]]; then
      for candidate in \
        /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
        /opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
        /opt/homebrew/opt/openjdk@25/libexec/openjdk.jdk/Contents/Home \
        /opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home; do
        if [[ -d "$candidate" ]]; then
          BRIDGE_JAVA_HOME="$candidate"
          break
        fi
      done
    fi
    if [[ -z "$BRIDGE_JAVA_HOME" ]]; then
      BRIDGE_JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home 2>/dev/null || true)}"
    fi
  fi

  if [[ -n "$GRADLE_BIN" && -n "$BRIDGE_JAVA_HOME" ]]; then
    echo "==> Building desktop extension runtime bridge (anymex_desktop_runtime.jar)..."
    JAVA_HOME="$BRIDGE_JAVA_HOME" $GRADLE_BIN -p "$DESKTOP_BRIDGE_DIR" shadowJar --no-daemon
  else
    echo "Warning: skipping desktop runtime JAR build (gradle='${GRADLE_BIN}', JAVA_HOME='${BRIDGE_JAVA_HOME}')" >&2
  fi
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

# Bundle desktop runtime bridge JAR into Resources and update local Runtime copy
if [[ -f "$DESKTOP_BRIDGE_JAR" ]]; then
  mkdir -p "${STAGED_APP}/Contents/Resources"
  cp -f "$DESKTOP_BRIDGE_JAR" "${STAGED_APP}/Contents/Resources/anymex_desktop_runtime.jar"
  BRIDGE_SHA="$(shasum -a 256 "$DESKTOP_BRIDGE_JAR" | awk '{print $1}')"
  printf '%s\n' "$BRIDGE_SHA" > "${STAGED_APP}/Contents/Resources/anymex_desktop_runtime.sha256"

  LOCAL_RUNTIME_DIR="$HOME/Documents/AnymeX/Runtime"
  if [[ -d "$LOCAL_RUNTIME_DIR" ]]; then
    TMP_JAR="${LOCAL_RUNTIME_DIR}/anymex_desktop_runtime.jar.new.$$"
    cp -f "$DESKTOP_BRIDGE_JAR" "$TMP_JAR"
    mv -f "$TMP_JAR" "${LOCAL_RUNTIME_DIR}/anymex_desktop_runtime.jar"
    printf '%s\n' "$BRIDGE_SHA" > "${LOCAL_RUNTIME_DIR}/.bundled_bridge_sha256"
    echo "==> Updated ${LOCAL_RUNTIME_DIR}/anymex_desktop_runtime.jar (${BRIDGE_SHA:0:12})"
  fi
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
