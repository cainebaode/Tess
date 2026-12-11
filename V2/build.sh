#!/bin/zsh
# Local Mac candidate. Never replaces the installed app or a previously staged build.
set -euo pipefail
cd "${0:A:h:h}"
project=V2/Tess
cache=.build/cache
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$project/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$project/Info.plist")
folder=".build/local/${version}-build${build}"
if [[ -z "${TESS_SIGNING_IDENTITY:-}" ]]; then folder="$folder/development"; fi
output="$folder/Tess.app"
model="${TESS_RELEASE_MODEL_DIRECTORY:-.build/models/qwenSmall}"
[[ ! -e "$output" ]] || { print -u2 "Already staged: $output"; exit 1; }
mkdir -p "$folder" "$cache"
xcodebuild -project "$project/Tess.xcodeproj" -scheme Tess -configuration Release \
  -destination 'platform=macOS,arch=arm64' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  -derivedDataPath "$cache/V2DerivedData" -clonedSourcePackagesDirPath "$cache/SourcePackages" \
  -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO build
stage=$(mktemp -d "$folder/.stage.XXXXXXXX")
app="$stage/Tess.app"
ditto "$cache/V2DerivedData/Build/Products/Release/Tess.app" "$app"
if [[ -n "${TESS_SIGNING_IDENTITY:-}" ]]; then
  pack="$app/Contents/Resources/BaseSpeechModel.tessmodel"
  ditto "$model" "$pack"
  python3 - "$pack" <<'PY'
import hashlib, json, sys
from pathlib import Path
root = Path(sys.argv[1]).resolve()
receipt = json.loads((root / ".tess-verified.json").read_text())
if receipt["repository"] != "aufklarer/Qwen3-ASR-0.6B-MLX-4bit" or not receipt["files"]:
    raise SystemExit("Expected the Qwen3-ASR 0.6B model")
for item in receipt["files"]:
    path = (root / item["path"]).resolve()
    if not path.is_relative_to(root) or path.stat().st_size != item["size"]:
        raise SystemExit("Invalid model path or size")
    digest = hashlib.sha256() if len(item["digest"]) == 64 else hashlib.sha1(f"blob {item['size']}\0".encode())
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(4194304), b""):
            digest.update(chunk)
    if digest.hexdigest() != item["digest"]:
        raise SystemExit(f"Model verification failed: {path.name}")
print("Verified offline model", receipt["revision"])
PY
  chmod -R a+rX "$pack"
  codesign --force --options runtime --timestamp --sign "$TESS_SIGNING_IDENTITY" --entitlements "$project/Tess.entitlements" "$app"
else
  codesign --force --sign - --entitlements "$project/Tess.entitlements" "$app"
  print 'Ad hoc development build without offline model. Do not install over a Developer ID build.'
fi
codesign --verify --deep --strict "$app"
mv "$app" "$output"
rmdir "$stage"
print "Built $output"
