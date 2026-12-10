#!/usr/bin/env bash
# Packages an UNSIGNED .app into a reproducible .ipa and writes the audit files next to it.
#
#   tools/ci/package-ipa.sh <App.app> <output-dir> [basename] [entitlements-dir]
#
# Reproducibility (see docs/BUILDING.md, "Reproducible IPA"):
#   - SOURCE_DATE_EPOCH (default: time of the last commit) sets every file and directory mtime
#   - TZ=UTC, so the zip's DOS timestamps do not depend on the runner's time zone
#   - files and directories get fixed modes (755 for directories and executables, 644 otherwise)
#   - zip entries are sorted with LC_ALL=C, no extra attributes (-X), no directory entries (-D)
# Limits: the Mach-O binary is only as reproducible as the pinned Xcode toolchain makes it.
# Run this on the same Xcode version (CI pins it) and compare the sha256 before trusting a rebuild.
set -euo pipefail

die() { echo "package-ipa: $*" >&2; exit 1; }

APP="${1:?usage: package-ipa.sh <App.app> <output-dir> [basename] [entitlements-dir]}"
OUT="${2:?usage: package-ipa.sh <App.app> <output-dir> [basename] [entitlements-dir]}"
NAME="${3:-HuaSideload-unsigned}"
ENT_DIR="${4:-HuaSideload}"

[ -d "$APP" ] || die "no app bundle at $APP"
[ "$(uname)" = Darwin ] || die "needs macOS (plutil, shasum); run it on the CI macOS runner"

if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
  SOURCE_DATE_EPOCH="$(git log -1 --format=%ct)"
fi
case "$SOURCE_DATE_EPOCH" in
  ''|*[!0-9]*) die "SOURCE_DATE_EPOCH must be a Unix time in seconds, got '$SOURCE_DATE_EPOCH'" ;;
esac
export SOURCE_DATE_EPOCH TZ=UTC LC_ALL=C

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/Payload" "$OUT"
# Absolute from here on: the zip below runs inside "$WORK", where a relative output path would not resolve
OUT="$(cd "$OUT" && pwd)"
cp -RX "$APP" "$WORK/Payload/"
APP_NAME="$(basename "$APP")"
STAGED="$WORK/Payload/$APP_NAME"

# Normalize mtimes and modes. Children are stamped before their parents (reverse walk order).
python3 -I - "$STAGED" "$SOURCE_DATE_EPOCH" <<'PY'
import os, sys
root, epoch = sys.argv[1], int(sys.argv[2])
paths = [root]
for dirpath, dirnames, filenames in os.walk(root):
    for name in dirnames + filenames:
        paths.append(os.path.join(dirpath, name))
for p in paths:
    if os.path.islink(p):
        continue
    if os.path.isdir(p):
        os.chmod(p, 0o755)
    else:
        mode = os.stat(p).st_mode
        os.chmod(p, 0o755 if mode & 0o111 else 0o644)
for p in reversed(paths):
    os.utime(p, (epoch, epoch), follow_symlinks=False)
PY

# Sorted file list, no directory entries, no extra attributes.
(cd "$WORK" && find Payload -mindepth 1 | LC_ALL=C sort > "$WORK/entries.txt")
IPA="$OUT/$NAME.ipa"
rm -f "$IPA"
(cd "$WORK" && zip -X -D -q -9 "$IPA" -@ < "$WORK/entries.txt")

(cd "$OUT" && shasum -a 256 "$NAME.ipa" > "$NAME.ipa.sha256")

# Audit files
plutil -p "$APP/Info.plist" > "$OUT/info-plist.txt"
plutil -extract CFBundleShortVersionString raw -o - "$APP/Info.plist" > "$OUT/version.txt"
plutil -extract CFBundleIdentifier raw -o - "$APP/Info.plist" > "$OUT/bundle-id.txt"

{
  echo "Signed: no (CODE_SIGNING_ALLOWED=NO). An unsigned build embeds no entitlements."
  if [ -e "$APP/embedded.mobileprovision" ] || [ -d "$APP/_CodeSignature" ]; then
    echo "WARNING: the bundle contains signing artifacts; it is not an unsigned build"
  fi
  echo "Entitlements the signer must apply (source files in $ENT_DIR/):"
  found=0
  for ent in "$ENT_DIR"/*.entitlements; do
    [ -e "$ent" ] || continue
    found=1
    echo "--- $ent"
    plutil -p "$ent"
  done
  [ "$found" = 1 ] || echo "(none)"
} > "$OUT/entitlements.txt"

# HealthKit needs both the entitlement and the usage strings, or the app is rejected or crashes at runtime.
HEALTHKIT=0
for ent in "$ENT_DIR"/*.entitlements; do
  [ -e "$ent" ] || continue
  if grep -q '"com.apple.developer.healthkit"' <(plutil -p "$ent"); then HEALTHKIT=1; fi
done
if [ "$HEALTHKIT" = 1 ]; then
  for key in NSHealthShareUsageDescription NSHealthUpdateUsageDescription; do
    grep -q "\"$key\"" "$OUT/info-plist.txt" || die "HealthKit entitlement present but Info.plist lacks $key"
  done
  echo "healthkit: entitlement and usage strings present" >> "$OUT/entitlements.txt"
fi

# Build paths in the binary (informational; the debug-prefix-map flags should remove them)
BIN="$APP/$(plutil -extract CFBundleExecutable raw -o - "$APP/Info.plist")"
{
  echo "Source-path strings left in the executable (expected: none):"
  strings -a "$BIN" | grep -E '/Users/|/Volumes/|/home/runner|/Applications/Xcode' | sort | uniq -c || true
} > "$OUT/path-leaks.txt"

{
  echo "ipa_sha256=$(cut -d' ' -f1 "$OUT/$NAME.ipa.sha256")"
  echo "source_date_epoch=$SOURCE_DATE_EPOCH"
  echo "commit=$(git rev-parse HEAD 2>/dev/null || echo unknown)"
  echo "executable_sha256=$(shasum -a 256 "$BIN" | cut -d' ' -f1)"
  echo "app_version=$(cat "$OUT/version.txt")"
  echo "bundle_id=$(cat "$OUT/bundle-id.txt")"
  echo "xcode=$(xcodebuild -version 2>/dev/null | tr '\n' ' ')"
  echo "runner_image=${ImageOS:-unknown}-${ImageVersion:-unknown}"
  echo "zip_entries=$(wc -l < "$WORK/entries.txt" | tr -d ' ')"
} > "$OUT/build-metadata.txt"

cat "$OUT/$NAME.ipa.sha256"
echo "Packaged $OUT/$NAME.ipa (SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH)"
