#!/bin/bash
# Developer: Sebastian Santos
# Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
set -euo pipefail
cd "$(dirname "$0")/.."
engine_config="${1:-Tests/EngineConfigReference.swift}"
[[ -f "$engine_config" ]] || { echo 'Pass the path to the repaired PUSH push-cli/CLIConfig.swift as the first argument.' >&2; exit 2; }
# Files PUSH Admin keeps as exact copies of the PUSH client sources (its previews use
# the same views and models). Checked only when this folder sits in the full PUSH repo.
if [[ -d ../push-ui && -d ../Shared ]]; then
    for copy in push-ui/DesignSystem.swift push-ui/AppProgressView.swift push-ui/RecoveryView.swift push-ui/StandaloneNoticeView.swift push-ui/MajorUpgradeDemoView.swift \
                Shared/AppProgress.swift Shared/AppPatchPolicy.swift Shared/VisualPolicy.swift; do
        cmp -s "../$copy" "Sources/$(basename "$copy")" || { echo "PUSH-Admin/Sources/$(basename "$copy") is out of step with $copy; copy it again." >&2; exit 1; }
    done
fi
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/push-admin-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
sources=()
for source in Sources/*.swift; do
    [[ "$source" == Sources/JamfDeploymentControls.swift || "$source" == Sources/JamfNameEditorView.swift || "$source" == Sources/JamfPublishSuccessView.swift || "$source" == Sources/JamfPublisherPage.swift || "$source" == Sources/SelfServicePage.swift || "$source" == Sources/WorkflowLibraryViews.swift || "$source" == Sources/AdminApp.swift || "$source" == Sources/WorkflowBuilderPage.swift || "$source" == Sources/WorkflowAssistantCard.swift || "$source" == Sources/WorkflowMessageEditor.swift || "$source" == Sources/WorkflowSimulationPage.swift || "$source" == Sources/MajorUpgradePage.swift || "$source" == Sources/SinglePopupPage.swift || "$source" == Sources/PopupExperienceControls.swift || "$source" == Sources/SetupAdvisorCard.swift || "$source" == Sources/DeploymentExportPage.swift || "$source" == Sources/SmartSetup.swift || "$source" == Sources/AppsPage.swift || "$source" == Sources/RecoverySettingsPage.swift || "$source" == Sources/WallpaperPage.swift || "$source" == Sources/NotificationHistoryPage.swift || "$source" == Sources/SetupWizardPage.swift || "$source" == Sources/ReadinessPage.swift || "$source" == Sources/EntraPage.swift ]] || sources+=("$source")
done
compiler_flags=()
if [[ "${PUSH_MACRO_SANDBOX_WORKAROUND:-0}" == 1 ]]; then compiler_flags=(-Xfrontend -disable-sandbox); fi
xcrun swiftc -swift-version 5 -module-cache-path "$test_dir/modules" ${compiler_flags[@]+"${compiler_flags[@]}"} \
    -framework Security -framework AppKit -framework SwiftUI -framework IOKit \
    "${sources[@]}" "$engine_config" Tests/JamfPublisherChecks.swift Tests/main.swift -o "$test_dir/tests"
"$test_dir/tests" "$PWD/Tests/Fixtures/red-pixel.png"
