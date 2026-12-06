#!/bin/bash
# shellcheck disable=SC2016,SC2154 # checks are evaluated later; scrub_program is loaded by eval
# Developer: Sebastian Santos
# Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
# Runs the postinstall credential scrubber's awk program on fixtures.
# Usage: bash Tests/postinstall-scrub-test.sh [awk-binary]   (default /usr/bin/awk)
set -euo pipefail
cd "$(dirname "$0")/.."
awk_binary="${1:-/usr/bin/awk}"
work="$(mktemp -d "${TMPDIR:-/tmp}/push-scrub-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
# Load only the scrub program definition from the real postinstall.
eval "$(sed -n '/^# BEGIN PUSH CREDENTIAL SCRUB$/,/^scrub_credentials() {$/p' Packaging/scripts/postinstall | sed '$d')"
passed=0
check() { if eval "$1"; then passed=$((passed + 1)); else echo "FAIL: $2" >&2; exit 1; fi; }
cat > "$work/config.yaml" <<'YAML'
# keep this comment
# clientSecret: "COMMENT-SECRET"
update:
  requirePasswordOnAppleSilicon: true
  targetVersion: "26.1"
ui:
  passwordPromptMessage: "Enter your Mac password"
auth:
  localAccount: "admin"
  localPassword: "PLAIN-SECRET-1"
  adminPW: PLAIN-SECRET-2
jamf:
  url: "https://jamf.example.com"
  clientSecret: |
    PLAIN-SECRET-3
    PLAIN-SECRET-3b
  eaName: "OS Update Compliance"
laps:
  enabled: true
  clientSecret: ""
custom:
  - api_key: "PLAIN-SECRET-4"
  - name: kept
inline: {password: PLAIN-SECRET-5}
debug:
  dryRun: true
YAML
"$awk_binary" -v report="$work/report" "$scrub_program" "$work/config.yaml" > "$work/out.yaml"
check '! grep -Eq "PLAIN-SECRET|COMMENT-SECRET" "$work/out.yaml"' "every credential value removed"
check 'grep -q "# keep this comment" "$work/out.yaml" && grep -q "requirePasswordOnAppleSilicon: true" "$work/out.yaml" && grep -q "passwordPromptMessage" "$work/out.yaml"' "unrelated settings kept"
check 'grep -q "eaName: \"OS Update Compliance\"" "$work/out.yaml" && grep -q "dryRun: true" "$work/out.yaml" && grep -q "name: kept" "$work/out.yaml" && grep -q "localAccount" "$work/out.yaml"' "settings after removed blocks kept"
check 'grep -qx "auth.localPassword" "$work/report" && grep -qx "auth.adminPW" "$work/report" && grep -qx "jamf.clientSecret" "$work/report" && grep -qx "laps.clientSecret" "$work/report" && grep -qx "custom.api_key" "$work/report"' "key paths reported"
check 'grep -q "line 2 (comment)" "$work/report" && grep -q "(flow-style)" "$work/report"' "credential comment and flow line reported"
check '! grep -Eq "PLAIN-SECRET|COMMENT-SECRET" "$work/report"' "report never contains values"
printf 'update:\n  targetVersion: "26.1"\n' > "$work/clean.yaml"
"$awk_binary" -v report="$work/clean-report" "$scrub_program" "$work/clean.yaml" > "$work/clean-out.yaml"
check 'cmp -s "$work/clean.yaml" "$work/clean-out.yaml" && [[ ! -s "$work/clean-report" ]]' "clean config unchanged and unreported"
echo "Passed $passed postinstall scrub checks with $awk_binary."
