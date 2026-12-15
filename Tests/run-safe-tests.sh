#!/bin/bash
# Developer: Sebastian Santos
# Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/push-safe-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
sources=()
for source in push-cli/*.swift; do
    [[ "$source" == push-cli/main.swift ]] || sources+=("$source")
done
xcrun swiftc -swift-version 5 -module-cache-path "$test_dir/modules" \
    Shared/PopupExperiencePolicy.swift Shared/AppPatchPolicy.swift Shared/AppleHardwarePolicy.swift Shared/AppleHardwareReader.swift Shared/MajorUpgradeDemoPolicy.swift Shared/SecureSupport.swift Shared/VisualPolicy.swift Shared/AppProgress.swift Shared/RecoveryPolicy.swift Shared/UserRequestChannel.swift "${sources[@]}" Tests/SecurityChecks.swift Tests/AppPatchingChecks.swift Tests/AppPromptChecks.swift Tests/AppProgressChecks.swift Tests/FollowUpChecks.swift Tests/main.swift -o "$test_dir/tests"
"$test_dir/tests"
bash Tests/postinstall-scrub-test.sh
