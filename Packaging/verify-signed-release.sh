#!/bin/bash
# Developer: Sebastian Santos
# Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
# Read-only checks of signed, notarized PUSH packages: the same checks push-cli
# self-update applies (Developer ID Installer for the Team ID, Apple chain, Gatekeeper
# "Notarized Developer ID", stapled ticket), plus every app and binary in the payload
# (Developer ID Application, same Team ID, hardened runtime, secure timestamp).
# Expands packages into a temporary folder only. Never installs or launches anything.
set -euo pipefail
[[ $# -ge 2 ]] || { echo 'Usage: verify-signed-release.sh TEAMID package.pkg [package.pkg…]' >&2; exit 2; }
team="$1"; shift
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo 'The Team ID must be 10 characters (A-Z, 0-9).' >&2; exit 2; }
work="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/push-verify.XXXXXX")"
trap '/bin/rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

check_package() {
    local pkg="$1" out
    echo "== $(basename "$pkg")"
    out="$(/usr/sbin/pkgutil --check-signature "$pkg")" || fail "pkgutil rejected $pkg"
    echo "$out"
    /usr/bin/grep -q 'Status: signed by a developer certificate issued by Apple for distribution' <<<"$out" || fail "$pkg is not Developer ID signed"
    # First chain entry is the leaf: it must be this team's Developer ID Installer.
    /usr/bin/awk '/Certificate Chain:/{getline; sub(/^[[:space:]]*1\.[[:space:]]*/, ""); print; exit}' <<<"$out" \
        | /usr/bin/grep -Eq "^Developer ID Installer: .*\\($team\\)\$" || fail "$pkg leaf is not Developer ID Installer ($team)"
    /usr/bin/grep -q 'Developer ID Certification Authority' <<<"$out" || fail "$pkg chain lacks Developer ID Certification Authority"
    /usr/bin/grep -Eq '^[[:space:]]*[0-9]+\.[[:space:]]*Apple Root CA$' <<<"$out" || fail "$pkg chain does not end at Apple Root CA"
    out="$(/usr/sbin/spctl --assess --type install --verbose=2 "$pkg" 2>&1)" || { echo "$out"; fail "Gatekeeper rejected $pkg"; }
    echo "$out"
    /usr/bin/grep -q ': accepted' <<<"$out" || fail "Gatekeeper did not accept $pkg"
    /usr/bin/grep -q '^source=Notarized Developer ID$' <<<"$out" || fail "$pkg is not notarized"
    /usr/bin/grep -Eq "^origin=Developer ID Installer: .*\\($team\\)\$" <<<"$out" || fail "$pkg origin is not Team ID $team"
    /usr/bin/xcrun stapler validate "$pkg" || fail "$pkg has no valid stapled ticket"
}

check_code() {
    local item="$1" details
    /usr/bin/codesign --verify --deep --strict --verbose=2 "$item" || fail "codesign rejected $item"
    details="$(/usr/bin/codesign --display --verbose=4 "$item" 2>&1)"
    /usr/bin/grep -Eq "^Authority=Developer ID Application: .*\\($team\\)\$" <<<"$details" || fail "$item is not Developer ID Application ($team)"
    /usr/bin/grep -q "^TeamIdentifier=$team\$" <<<"$details" || fail "$item has another Team ID"
    /usr/bin/grep -Eq '^CodeDirectory .*flags=.*\(runtime\)' <<<"$details" || fail "$item lacks the hardened runtime"
    /usr/bin/grep -q '^Timestamp=' <<<"$details" || fail "$item has no secure timestamp"
    if /usr/bin/codesign --display --entitlements - "$item" 2>/dev/null | /usr/bin/grep -q 'get-task-allow'; then fail "$item carries get-task-allow"; fi
    echo "ok  $(basename "$item")"
}

check_payload() {
    local pkg="$1" dest found=0 item
    dest="$work/$(/usr/bin/basename "$pkg" .pkg)"
    /usr/sbin/pkgutil --expand-full "$pkg" "$dest"
    # Inside-out: standalone Mach-O binaries first, then every app bundle (whose
    # nested code --deep --strict covers), then Gatekeeper's notarization check.
    while IFS= read -r -d '' item; do
        if /usr/bin/file -b "$item" | /usr/bin/grep -q 'Mach-O'; then check_code "$item"; found=$((found + 1)); fi
    done < <(/usr/bin/find "$dest" -path '*.app' -prune -o -type f -perm -u+x -print0)
    while IFS= read -r -d '' item; do
        check_code "$item"
        /usr/sbin/spctl --assess --type execute --verbose=2 "$item" || fail "Gatekeeper rejected $item"
        found=$((found + 1))
    done < <(/usr/bin/find "$dest" -name '*.app' -type d -prune -print0)
    [[ "$found" -gt 0 ]] || fail "no signed code found in $pkg"
    # Nested PUSH installer packages (Admin resources) must be Developer ID Installer signed too.
    while IFS= read -r -d '' item; do
        case "$(/usr/bin/basename "$item")" in
            PUSH-Client-*.pkg|PUSH-Tahoe-Readiness.pkg)
                /usr/sbin/pkgutil --check-signature "$item" | /usr/bin/grep -Eq "Developer ID Installer: .*\\($team\\)" || fail "nested $item is not signed by $team"
                echo "ok  nested $(/usr/bin/basename "$item")";;
        esac
    done < <(/usr/bin/find "$dest" -path '*/Resources/*.pkg' -type f -print0)
}

for pkg in "$@"; do
    [[ -f "$pkg" && ! -L "$pkg" ]] || fail "no package at $pkg"
    check_package "$pkg"
    check_payload "$pkg"
done
echo "All signature, notarization and payload checks passed for Team ID $team."
