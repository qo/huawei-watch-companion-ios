#!/usr/bin/env bash
# Repository policy checks used by the "audit" job in .github/workflows/ci.yml. Run from the repo root.
#   tools/ci/audit.sh deps       zero third-party Swift dependencies (Package.resolved / remote packages)
#   tools/ci/audit.sh pins       every `uses:` in .github/workflows is pinned to a full commit SHA
#   tools/ci/audit.sh telemetry  no analytics/crash-reporting SDKs, and no network host outside the allowlist
set -euo pipefail

die() { echo "audit: FAIL: $*" >&2; exit 1; }
ok() { echo "audit: ok: $*"; }

check_deps() {
  # Swift Package Manager writes pins only for remote packages (local packages are not pinned).
  python3 -I - <<'PY'
import json, pathlib, sys
bad = []
for path in pathlib.Path(".").rglob("Package.resolved"):
    if ".git" in path.parts or ".build" in path.parts:
        continue
    data = json.loads(path.read_text())
    pins = data.get("pins") or data.get("object", {}).get("pins") or []
    for pin in pins:
        bad.append(f"{path}: {pin.get('identity') or pin.get('package')}")
if bad:
    print("remote Swift packages are not allowed by policy:\n  " + "\n  ".join(bad))
    sys.exit(1)
print("no Package.resolved pins")
PY
  # Remote declarations in manifests and in project.yml (XcodeGen `packages:` with `url:`)
  if grep -rn --include=Package.swift -E '\.package\(\s*url:' . ; then
    die "Package.swift declares a remote dependency (policy: none)"
  fi
  if grep -n -E '^\s*url:' project.yml; then
    die "project.yml declares a remote package (policy: none)"
  fi
  ok "zero third-party Swift dependencies"
}

check_pins() {
  local bad=0 file line uses ref
  while IFS= read -r file; do
    while IFS= read -r line; do
      uses="${line#*uses:}"
      uses="$(echo "$uses" | sed -E 's/#.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//; s/^["'\'']//; s/["'\'']$//')"
      case "$uses" in
        ./*|docker://*)
          if [[ "$uses" == docker://* && "$uses" != *@sha256:* ]]; then
            echo "$file: docker image not pinned by digest: $uses" >&2; bad=1
          fi
          continue ;;
      esac
      ref="${uses##*@}"
      if [[ "$uses" != *@* ]] || ! [[ "$ref" =~ ^[0-9a-f]{40}$ ]]; then
        echo "$file: not pinned to a full commit SHA: $uses" >&2; bad=1
      fi
    done < <(grep -E '^\s*(-\s*)?uses:' "$file" || true)
  done < <(find .github/workflows -type f \( -name '*.yml' -o -name '*.yaml' \))
  [ "$bad" = 0 ] || die "unpinned actions (pin by commit SHA, keep the version in a comment)"
  ok "all actions pinned by commit SHA"
}

check_telemetry() {
  # SDK identifiers that would send data off the device. Matched as whole words, case-sensitive where it matters.
  # Prefix matches (Firebase*, FirebaseCore, ...) plus whole-word SDK module names
  local sdks='\bFirebase[A-Za-z]*|\bCrashlytics|\bSentry|\bAmplitude|\bMixpanel|\bAppCenter|\bSEGAnalytics|\bDatadog|\bBugsnag|\bFlurry|\bGoogleAnalytics|\bAppsFlyer|\bInstabug|\bRaygun|\bbranch\.io|import +(Segment|Adjust|Heap|Branch)\b'
  # Only existing paths: grep exits 2 on a missing path even when it also matched, which would hide a hit.
  local targets=() p
  for p in HuaSideload Packages Package.swift project.yml; do
    [ -e "$p" ] && targets+=("$p")
  done
  local hits=0
  grep -rnE --include='*.swift' --include='*.yml' --include='Package.swift' --include='Package.resolved' --include='*.plist' \
      "($sdks)" "${targets[@]}" && hits=1 || true
  [ "$hits" = 0 ] || die "analytics or crash-reporting SDK reference found (the app sends no telemetry)"
  # Every https host named in app sources must be on the allowlist (tools/ci/allowed-hosts.txt).
  local hosts allow
  allow="tools/ci/allowed-hosts.txt"
  [ -f "$allow" ] || die "missing $allow"
  hosts="$(grep -rhoE --include='*.swift' 'https?://[A-Za-z0-9._-]+' HuaSideload Packages 2>/dev/null \
    | sed -E 's#https?://##' | sort -u || true)"
  local unlisted=0 listed
  listed="$(sed -E 's/#.*$//; s/[[:space:]]+$//' "$allow" | grep -vE '^\s*$' || true)"
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    if ! grep -qxF "$h" <<< "$listed"; then
      echo "host not in $allow: $h" >&2; unlisted=1
    fi
  done <<< "$hosts"
  [ "$unlisted" = 0 ] || die "network host(s) outside the allowlist; add them to $allow with a reason, or remove them"
  ok "no analytics SDKs; all app-source hosts are allowlisted"
}

case "${1:-}" in
  deps) check_deps ;;
  pins) check_pins ;;
  telemetry) check_telemetry ;;
  *) echo "usage: $0 deps|pins|telemetry" >&2; exit 2 ;;
esac
