#!/bin/zsh
set -euo pipefail
task_root="${0:A:h:h}"
cd "$task_root"
task_project="${TESS_PROJECT_DIR:-Tess}"
task_sources="$task_project/Sources"
task_checks="$task_project/Checks"
task_output="${task_project:h}/.build/verification/checks"
mkdir -p "$task_output" .build/cache/CheckModuleCache
xcrun swiftc -swift-version 6 -strict-concurrency=complete -parse-as-library -target arm64-apple-macos26.0 \
  -module-cache-path .build/cache/CheckModuleCache \
  "$task_sources/LocalStore.swift" "$task_sources/TextService.swift" "$task_sources/APIConfiguration.swift" \
  "$task_sources/SpeechVocabulary.swift" "$task_checks/SpeechCorrectionCheck.swift" -o "$task_output/speech-correction-check"
task_endpoint=$(mktemp -t tess-check-endpoint)
python3 "$task_checks/text_service_fixture.py" "$task_endpoint" &
task_server=$!
trap 'kill "$task_server" 2>/dev/null || true; rm -f "$task_endpoint"' EXIT
for task_attempt in {1..50}; do
  [[ -s "$task_endpoint" ]] && break
  sleep 0.1
done
[[ -s "$task_endpoint" ]]
TESS_TEST_TEXT_URL="$(cat "$task_endpoint")" "$task_output/speech-correction-check"
