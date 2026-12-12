#!/bin/zsh
set -euo pipefail
task_root="${0:A:h:h}"
cd "$task_root"
task_project="${TESS_PROJECT_DIR:-Tess}"
task_sources="$task_project/Sources"
task_checks="$task_project/Checks"
task_output="${task_project:h}/.build/verification/checks"
mkdir -p "$task_output" .build/cache/CheckModuleCache
# Keep value types/gesture logic current, without linking native permission or device services.
python3 - "$task_sources" "$task_output/InteractionTypes.swift" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1])
def section(file, start, end):
    text = (source / file).read_text()
    return text[text.index(start):text.index(end)]
types = [
    "import AppKit\nimport Carbon\nimport Foundation\n",
    section("ASRService.swift", "enum ASRModel:", "\nenum ASRModelState:"),
    section("AudioRecorder.swift", "struct RecordedAudio:", "\nstruct AudioInputDevice:"),
    section("HotkeyService.swift", "enum ShortcutAction:", "\n@MainActor @Observable final class HotkeyService"),
    (source / "HotkeyService.swift").read_text().split("struct RecordKeyGesture {", 1)[1],
    section("HUDView.swift", "enum HUDPhase:", "\n/// One presentation"),
    section("SettingsView.swift", "enum SettingsSection:", "\nprivate struct ShortcutRecorder:"),
]
types[4] = "struct RecordKeyGesture {" + types[4]
if (source / "SelectionRewrite.swift").is_file():
    types.extend([
        section("PanelDictation.swift", "import Observation", "\nextension PanelDictation {"),
        section("SelectionRewrite.swift", "private struct RewriteDraft:", "\n@MainActor final class SelectionRewriteWindow:"),
        (source / "SelectionRewriteDiff.swift").read_text(),
    ])
if (source / "StudioStore.swift").is_file():
    types.append((source / "StudioStore.swift").read_text())
Path(sys.argv[2]).write_text("\n".join(types))
PY
xcrun swiftc -D TESS_INTERNAL_CHECKS -swift-version 6 -strict-concurrency=complete -parse-as-library -target arm64-apple-macos26.0 \
  -module-cache-path .build/cache/CheckModuleCache \
  "$task_output/InteractionTypes.swift" "$task_sources/Localization.swift" "$task_sources/SpeechLearning.swift" \
  "$task_sources/SpeechInputObservation.swift" "$task_sources/AppModel.swift" "$task_sources/LocalStore.swift" \
  "$task_sources/APIConfiguration.swift" "$task_sources/TextService.swift" "$task_sources/SpeechVocabulary.swift" \
  "$task_checks/InteractionCheck.swift" "$task_checks/SpeechLearningCheck.swift" -o "$task_output/interaction-check"
task_endpoint=$(mktemp -t tess-interaction-endpoint)
python3 "$task_checks/text_service_fixture.py" "$task_endpoint" &
task_server=$!
trap 'kill "$task_server" 2>/dev/null || true; rm -f "$task_endpoint"' EXIT
for task_attempt in {1..50}; do
  [[ -s "$task_endpoint" ]] && break
  sleep 0.1
done
[[ -s "$task_endpoint" ]]
TESS_TEST_TEXT_URL="$(cat "$task_endpoint")" "$task_output/interaction-check"
if [[ -f "$task_sources/StudioStore.swift" ]]; then
  task_flags=(-swift-version 6 -strict-concurrency=complete -parse-as-library -target arm64-apple-macos26.0
              -module-cache-path .build/cache/CheckModuleCache)
  xcrun swiftc "${task_flags[@]}" "$task_sources/StudioStore.swift" "$task_checks/StudioStoreCheck.swift" -o "$task_output/studio-store-check"
  "$task_output/studio-store-check"
  xcrun swiftc "${task_flags[@]}" "$task_sources"/{StudioStore,LocalStore,APIConfiguration,TextService,SpeechVocabulary,StudioComposition}.swift \
    "$task_checks/StudioCompositionCheck.swift" -o "$task_output/studio-composition-check"
  TESS_TEST_TEXT_URL="$(cat "$task_endpoint")" "$task_output/studio-composition-check"
  xcrun swiftc "${task_flags[@]}" "$task_sources/ScreenshotTable.swift" "$task_checks/ScreenshotTableCheck.swift" -o "$task_output/table-check"
  "$task_output/table-check"
fi
