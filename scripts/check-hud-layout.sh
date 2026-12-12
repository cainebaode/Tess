#!/bin/zsh
set -euo pipefail
task_root="${0:A:h:h}"
cd "$task_root"
task_output="${1:-$task_root/.build/verification/hud-layout}"
task_project="${TESS_PROJECT_DIR:-Tess}"
task_design="$task_project/Sources/Design"
task_spirit=()
if [[ -f "$task_design/RecordingSpirit.swift" ]]; then
  task_spirit+=("$task_design/RecordingSpirit.swift")
fi
mkdir -p "$task_output" .build/verification/checks .build/cache/CheckModuleCache
xcrun swiftc -swift-version 6 -strict-concurrency=complete -parse-as-library -target arm64-apple-macos26.0 \
  -module-cache-path .build/cache/CheckModuleCache \
  "$task_project/Sources/HUDView.swift" "$task_design/SettingsTheme.swift" "$task_design/TessBrand.swift" \
  "${task_spirit[@]}" "$task_design/TessIconMotion.swift" "$task_project/Checks/HUDLayoutCheck.swift" -o .build/verification/checks/hud-layout-check
.build/verification/checks/hud-layout-check "$task_output"
