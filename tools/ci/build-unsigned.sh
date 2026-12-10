#!/usr/bin/env bash
# Unsigned Release build for iphoneos (macOS only). Used by ci.yml, build-ipa.yml and signed-ipa.yml.
#   tools/ci/build-unsigned.sh [bundle-id]
# Output: build/Release-iphoneos/HuaSideload.app and build/xcodebuild.log
# The team ID is always empty here: signing happens outside the build (Sideloadly/AltStore on Windows, or signed-ipa.yml).
set -euo pipefail

die() { echo "build-unsigned: $*" >&2; exit 1; }
[ "$(uname)" = Darwin ] || die "needs macOS (xcodebuild)"
command -v xcodegen >/dev/null || die "XcodeGen not on PATH (see .github/actions/install-xcodegen)"

export HUASIDELOAD_BUNDLE_ID="${1:-${HUASIDELOAD_BUNDLE_ID:-com.example.huasideload}}"
export HUASIDELOAD_TEAM_ID=""
./generate.sh

ROOT="$(pwd -P)"
mkdir -p build
# -scheme (not -target): the scheme also builds the local Swift package (Packages/WatchCore) that the app depends on.
# The debug-prefix-map flags stop the runner's source paths from ending up in the binary (see docs/BUILDING.md).
set -o pipefail
xcodebuild \
  -project HuaSideload.xcodeproj \
  -scheme HuaSideload \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  SYMROOT="$ROOT/build" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  "OTHER_CFLAGS=\$(inherited) -fdebug-prefix-map=$ROOT=/build/src" \
  "OTHER_SWIFT_FLAGS=\$(inherited) -debug-prefix-map $ROOT=/build/src" \
  build 2>&1 | tee build/xcodebuild.log

APP="build/Release-iphoneos/HuaSideload.app"
[ -d "$APP" ] || die "expected $APP after the build"
echo "Built $APP"
