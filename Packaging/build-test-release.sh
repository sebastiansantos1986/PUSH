#!/bin/bash
# Developer: Sebastian Santos — PUSH-DEV-SEBASTIAN-SANTOS
# Build only. Does not install, activate, download macOS or request a restart.
set -euo pipefail
cd "$(dirname "$0")/.."
repo="$PWD"
output="${1:-$repo/artifacts}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
client_version="$(sed -n 's/^let cliVersion = "\([0-9.]*\)"/\1/p' push-cli/main.swift)"
admin_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' PUSH-Admin/Packaging/Info.plist)"
[[ "$client_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$admin_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
flags=()
if [[ "${PUSH_MACRO_SANDBOX_WORKAROUND:-0}" == 1 ]]; then flags=('OTHER_SWIFT_FLAGS=$(inherited) -Xfrontend -disable-sandbox'); fi
xcodebuild -project PUSH.xcodeproj -scheme PUSH-All -configuration Release \
    -derivedDataPath "$output/DerivedData" CODE_SIGNING_ALLOWED=NO \
    'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO ${flags[@]+"${flags[@]}"} build
# Signing mode (optional; default is the ad-hoc/unsigned local test build):
#   PUSH_CODESIGN_IDENTITY   Developer ID Application identity (hardened runtime + timestamp)
#   PUSH_INSTALLER_IDENTITY  Developer ID Installer identity (signs the packages)
#   PUSH_SIGNING_KEYCHAIN    optional keychain holding both identities
#   PUSH_NOTARIZE=1          notarize + staple (needs PUSH_NOTARY_KEY_PATH, PUSH_NOTARY_KEY_ID,
#                            PUSH_NOTARY_ISSUER_ID, or PUSH_NOTARY_PROFILE; see Packaging/notarize-package.sh)
#   PUSH_BUILD_ADMIN=0       skip PUSH Admin (default 1)
if [[ -n "${PUSH_CODESIGN_IDENTITY:-}" || -n "${PUSH_INSTALLER_IDENTITY:-}" ]]; then
    [[ -n "${PUSH_CODESIGN_IDENTITY:-}" && -n "${PUSH_INSTALLER_IDENTITY:-}" ]] || { echo 'Signing mode needs both PUSH_CODESIGN_IDENTITY and PUSH_INSTALLER_IDENTITY.' >&2; exit 2; }
fi
if [[ "${PUSH_NOTARIZE:-0}" == 1 && -z "${PUSH_INSTALLER_IDENTITY:-}" ]]; then echo 'PUSH_NOTARIZE=1 needs signing mode.' >&2; exit 2; fi
notarize() { if [[ "${PUSH_NOTARIZE:-0}" == 1 ]]; then bash Packaging/notarize-package.sh "$1"; fi; }
bash Packaging/build-local-package.sh "$output/DerivedData/Build/Products/Release" "$output/PUSH-Engine-$client_version.pkg"
bash Packaging/build-client-package.sh "$output/PUSH-Engine-$client_version.pkg" "$output/PUSH-Client-$client_version.pkg"
# Notarize and staple the client before Admin embeds it, so the embedded copy is the release copy.
notarize "$output/PUSH-Client-$client_version.pkg"
packages=("PUSH-Client-$client_version.pkg")
if [[ "${PUSH_BUILD_ADMIN:-1}" == 1 ]]; then
    PUSH_CLIENT_PACKAGE="$output/PUSH-Client-$client_version.pkg" bash PUSH-Admin/Packaging/build.sh "$output/Admin"
    notarize "$output/Admin/PUSH-Admin-$admin_version.pkg"
    packages+=("Admin/PUSH-Admin-$admin_version.pkg")
fi
# Relative names, so `shasum -a 256 -c SHA256SUMS.txt` works from the output folder and the
# client line matches what push-cli self-update looks for (PUSH-Client-<version>.pkg).
(cd "$output" && /usr/bin/shasum -a 256 "${packages[@]}" > SHA256SUMS.txt)
printf 'Built client %s and Admin %s in %s (signing: %s). Nothing was installed or activated.\n' "$client_version" "$admin_version" "$output" "$([[ -n "${PUSH_INSTALLER_IDENTITY:-}" ]] && echo 'Developer ID' || echo 'ad-hoc/unsigned')"
