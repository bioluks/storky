#!/usr/bin/env bash
# Reproducible Android release build.
#
#   scripts/build-android.sh            unsigned split APKs (what F-Droid builds)
#   scripts/build-android.sh --sign     same bytes, then signed with the release key
#
# Signing reads STORKY_KEYSTORE / STORKY_KEYSTORE_PASSWORD / STORKY_KEY_ALIAS /
# STORKY_KEY_PASSWORD. The APK is built UNSIGNED first and signed afterwards
# with a pinned apksigner, preserving the unsigned APK's existing alignment
# so F-Droid can verify an independently rebuilt APK.
# See https://f-droid.org/docs/Reproducible_Builds/
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"

# Flutter's AOT snapshot (libapp.so) and native plugins embed absolute
# source paths, so the build must run at the same path F-Droid uses.
# The recipe builds at this exact path too (see fdroid/com.askingmeric.storky.yml).
BUILD_ROOT=/tmp/storky-build/com.askingmeric.storky
if [[ "$SRC" == "$(realpath "$BUILD_ROOT" 2>/dev/null || true)" ]]; then
  echo 'Run this script from a checkout outside the release build directory.' >&2
  exit 1
fi
build_parent="$(dirname "$BUILD_ROOT")"
mkdir -m 700 "$build_parent" 2>/dev/null || :
if [[ ! -d "$build_parent" || -L "$build_parent" || ! -O "$build_parent" ]]; then
  echo 'The release build parent must be a directory owned by the current user.' >&2
  exit 1
fi
# Do not overwrite a pre-existing checkout or a concurrent build.
mkdir -m 700 "$BUILD_ROOT" || exit 1
trap 'cd "$SRC"; /bin/rm -rf -- "$BUILD_ROOT"' EXIT
git clone --quiet --no-hardlinks "$SRC" "$BUILD_ROOT"
git -C "$BUILD_ROOT" checkout --quiet "$(git -C "$SRC" rev-parse HEAD)"
cd "$BUILD_ROOT"

SIGN=0
if [[ "${1:-}" == "--sign" ]]; then SIGN=1; fi

export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
SIGNING_BUILD_TOOLS="36.0.0"
ABIS=(armeabi-v7a arm64-v8a x86_64)
OUT=dist/android
FLUTTER=.flutter/bin/flutter

# Deterministic environment.
export SOURCE_DATE_EPOCH="$(git log -1 --format=%ct)"
export TZ=UTC LC_ALL=C.UTF-8
export PUB_CACHE="$PWD/.pub-cache"

bash scripts/bootstrap-flutter.sh
"$FLUTTER" config --no-analytics >/dev/null
"$FLUTTER" pub get --enforce-lockfile

mkdir -p "$OUT"
VERSION="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)"
# Match the per-ABI F-Droid build, including the Flutter target list.
for platform in android-arm android-arm64 android-x64; do
  "$FLUTTER" build apk --release --split-per-abi --target-platform "$platform"
  case "$platform" in
    android-arm) abi=armeabi-v7a ;;
    android-arm64) abi=arm64-v8a ;;
    android-x64) abi=x86_64 ;;
  esac
  cp "build/app/outputs/flutter-apk/app-${abi}-release.apk" "$OUT/storky-${VERSION}-${abi}-unsigned.apk"
done

if (( SIGN )); then
  for v in STORKY_KEYSTORE STORKY_KEYSTORE_PASSWORD STORKY_KEY_ALIAS STORKY_KEY_PASSWORD; do
    [[ -n "${!v:-}" ]] || { echo "missing $v" >&2; exit 1; }
  done
  APKSIGNER="$ANDROID_HOME/build-tools/$SIGNING_BUILD_TOOLS/apksigner"
  [[ -x "$APKSIGNER" ]] || { echo "install build-tools;$SIGNING_BUILD_TOOLS" >&2; exit 1; }
  for abi in "${ABIS[@]}"; do
    in="$OUT/storky-${VERSION}-${abi}-unsigned.apk"
    out="$OUT/storky-${VERSION}-${abi}.apk"
    "$APKSIGNER" sign \
      --ks "$STORKY_KEYSTORE" --ks-pass env:STORKY_KEYSTORE_PASSWORD \
      --ks-key-alias "$STORKY_KEY_ALIAS" --key-pass env:STORKY_KEY_PASSWORD \
      --v1-signing-enabled false --v2-signing-enabled true --v3-signing-enabled true \
      --v4-signing-enabled false --alignment-preserved \
      --out "$out" "$in"
    "$APKSIGNER" verify --print-certs "$out"
  done
fi
(cd "$OUT" && sha256sum ./*.apk > SHA256SUMS)
cat "$OUT/SHA256SUMS"
mkdir -p "$SRC/dist/android"
cp "$OUT"/*.apk "$OUT/SHA256SUMS" "$SRC/dist/android/"
