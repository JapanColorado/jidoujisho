#!/usr/bin/env bash
# Installs the newest release (default) or debug yuuna APK on the connected adb device.
# Usage: scripts/install.sh [release|debug]
set -euo pipefail
cd "$(dirname "$0")/../yuuna"

type="${1:-release}"
case "$type" in
  release) build_task="build"; pattern="*-release.apk" ;;
  debug) build_task="build-debug"; pattern="*-debug.apk" ;;
  *) echo "install: unknown build type '$type' (expected release or debug)" >&2; exit 2 ;;
esac

apk="$(ls -t build/app/outputs/flutter-apk/$pattern 2>/dev/null | head -n1 || true)"
[ -n "$apk" ] || { echo "install: no $type APK found; run 'pixi run $build_task' first" >&2; exit 1; }

echo "install: $apk"
if ! out="$(adb install -r "$apk" 2>&1)"; then
  echo "$out" >&2
  if grep -q "INSTALL_FAILED_UPDATE_INCOMPATIBLE" <<<"$out"; then
    echo "install: the installed app is signed with a different key. Uninstalling wipes app data:" >&2
    echo "    adb uninstall app.arianneorpilla.yuuna" >&2
  fi
  exit 1
fi
echo "$out"
