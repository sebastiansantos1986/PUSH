#!/bin/bash
# Developer: Sebastian Santos
# Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
# Notarize one Developer ID Installer-signed package with an App Store Connect API key,
# then staple and validate the ticket. Never installs or opens the package.
#
#   PUSH_NOTARY_KEY_PATH   path to the AuthKey_<id>.p8 file (keep it mode 600, outside Git)
#   PUSH_NOTARY_KEY_ID     the key's ID
#   PUSH_NOTARY_ISSUER_ID  the issuer ID shown above the key list in App Store Connect
#   PUSH_NOTARY_TIMEOUT    optional notarytool wait limit (default 30m)
#
# Or, on your own Mac: PUSH_NOTARY_PROFILE=<name> uses a notarytool keychain profile you
# created yourself with `xcrun notarytool store-credentials <name>` (Apple ID +
# app-specific password, or an API key). The secret stays in your login keychain.
set -euo pipefail
[[ $# == 1 ]] || { echo 'Usage: notarize-package.sh /absolute/package.pkg' >&2; exit 2; }
package="$1"
[[ -f "$package" && ! -L "$package" ]] || { echo "No package at $package" >&2; exit 1; }
if [[ -z "${PUSH_NOTARY_PROFILE:-}" ]]; then
    : "${PUSH_NOTARY_KEY_PATH:?Set PUSH_NOTARY_KEY_PATH (or PUSH_NOTARY_PROFILE)}" "${PUSH_NOTARY_KEY_ID:?Set PUSH_NOTARY_KEY_ID}" "${PUSH_NOTARY_ISSUER_ID:?Set PUSH_NOTARY_ISSUER_ID}"
    [[ -f "$PUSH_NOTARY_KEY_PATH" ]] || { echo 'The notary API key file is missing.' >&2; exit 1; }
fi
# Apple only notarizes signed packages; fail early instead of spending a submission.
/usr/sbin/pkgutil --check-signature "$package" | /usr/bin/grep -q 'Developer ID Installer: ' || { echo "$package is not Developer ID Installer signed." >&2; exit 1; }
if [[ -n "${PUSH_NOTARY_PROFILE:-}" ]]; then
    auth=(--keychain-profile "$PUSH_NOTARY_PROFILE")
else
    auth=(--key "$PUSH_NOTARY_KEY_PATH" --key-id "$PUSH_NOTARY_KEY_ID" --issuer "$PUSH_NOTARY_ISSUER_ID")
fi
work="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/push-notary.XXXXXX")"
trap '/bin/rm -rf "$work"' EXIT
echo "Submitting $(basename "$package") for notarization…"
status=0
/usr/bin/xcrun notarytool submit "$package" "${auth[@]}" --wait --timeout "${PUSH_NOTARY_TIMEOUT:-30m}" \
    --output-format json > "$work/submit.json" || status=$?
submission="$(/usr/bin/plutil -extract id raw -o - "$work/submit.json" 2>/dev/null || true)"
result="$(/usr/bin/plutil -extract status raw -o - "$work/submit.json" 2>/dev/null || true)"
echo "Submission ${submission:-unknown}: ${result:-no status} (notarytool exit $status)"
if [[ -n "$submission" ]]; then
    # The log lists any rejected binaries; it contains no credentials.
    /usr/bin/xcrun notarytool log "$submission" "${auth[@]}" "$work/log.json" >/dev/null 2>&1 && /bin/cat "$work/log.json" || true
fi
[[ "$status" == 0 && "$result" == Accepted ]] || { echo "Notarization did not succeed for $(basename "$package")." >&2; exit 1; }
/usr/bin/xcrun stapler staple "$package"
/usr/bin/xcrun stapler validate "$package"
echo "Notarized and stapled $(basename "$package")."
